# ACE mtree: hypotheses about plans that read too much (pgEdge/ace#293)

Source: local run on main d354125, 2026-12-04, two PG 18.7 nodes, trees of 200 to 3000 leaves. Each item below is a hypothesis to confirm or refute on a stand, mainly at a large tree size (100k to 200k leaves) where the planner can choose differently.

## How to see the plans

- Load `auto_explain` on every node: `log_min_duration = 0`, `log_nested_statements = on`, `log_analyze = on`, `log_timing = off`, `log_buffers = on`, `log_format = json`, `log_settings = on`; write the log as `jsonlog`. For `mtree build` on a large tree, raise `log_min_duration` (about 10 ms), otherwise every leaf hash query is logged.
- ACE sessions have `application_name = 'ACE'`; filter DML of the test by another application name.
- `Settings` in each plan shows `enable_seqscan: off` when ACE runs with the default `postgres.keep_server_seqscan: false`.
- What counts as a problem: a `Seq Scan` on a user table or an ACE table (with `"Disabled": true` the planner had no other path); an Index Scan or Index Only Scan without `Index Cond` that returns many rows; any scan where `Rows Removed by Filter` is much larger than `Actual Rows`; a Bitmap Heap Scan on a tree table whose `Recheck Cond` is only `node_level = 0` and that returns (rows + removed) close to the leaf count. Multiply rows by `Actual Loops`.
- A small block size with `--override-block-size` (10 to 20 rows) gives 100k to 200k leaves from 1M to 4M rows. Change only a few leaves per step, so a query that reads the whole tree is easy to see.
- Run each scenario twice: default config, and `keep_server_seqscan: true`. Where it matters, run once right after `build` (no statistics on the tree table) and once after `ANALYZE pgedge_ace.<tree table>`.

## H1. Counter update after CDC: leaf lookup reads half of the leaf level per key when the tree table has no statistics

- Where: `UpdateMtreeCounters` (db/queries/templates.go), the `LATERAL (SELECT ... ORDER BY range_start DESC, node_position DESC LIMIT 1)` lookup. Runs in `mtree update`, `mtree table-diff` (CDC drain) and `mtree listen`.
- Hypothesis: right after `build` the tree table has `reltuples` but no column statistics. The planner estimates the lookup at 1 row and chooses Bitmap Heap Scan + top-N Sort instead of Index Scan Backward on `(range_start, node_position) WHERE node_level = 0`. Each key then reads all leaves with `range_start <= key`, so the cost is O(keys × leaves), the problem that #260 fixed. It lasts until autoanalyze runs on the tree table. `enable_seqscan = off` does not prevent it (it is not a Seq Scan).
- Evidence: 500 leaves, 5000 keys: Bitmap Heap Scan, 1 014 000 leaf rows read (about 203 per key). Same query after `ANALYZE` of the tree table: Index Scan Backward, 1 row per key. Seen with both configs.
- Reproduce: build a tree, at once run the lookup by hand (`EXPLAIN (ANALYZE, BUFFERS)` of the subquery over `generate_series` keys) or apply a CDC batch with a few thousand keys; then `ANALYZE` the tree table and repeat. At 200k leaves measure buffers and time per batch in both states. Also check after splits and after `--rebalance` renumbering (many new rows in the tree table).
- Expected if true: Bitmap Heap Scan with actual rows per loop ≈ half the leaf count before ANALYZE; Index Scan Backward with 1 row per loop after.
- Possible fix to test: `ANALYZE` of the tree table at the end of `build` (and after split/merge renumbering).

## H2. Counter update after CDC: the final UPDATE reads the whole leaf level for every batch

- Where: the outer `UPDATE {{.MtreeTable}} mt ... FROM blocks_to_update b WHERE mt.node_level = 0 AND mt.node_position = b.node_position` in `UpdateMtreeCounters`.
- Hypothesis: `blocks_to_update` is a GROUP BY and is estimated at 200 rows. The planner joins it by Hash Join with a scan of the whole leaf level (Bitmap Heap Scan on `node_level = 0` with the default config, Seq Scan with `keep_server_seqscan: true`), even when a batch touches a few leaves. At a large tree it may switch to a Nested Loop with PK probes; this is not known.
- Evidence: 500 leaves: Hash Join, inner side 504 rows; 3000 leaves with `keep_server_seqscan: true`: Seq Scan of the tree table, about 6000 rows, for a batch that changed a few leaves.
- Reproduce: tree of 100k to 200k leaves, a CDC batch with 10 to 100 keys in a few leaves (`mtree update` after a small DML), both configs, with and without tree statistics.
- Expected if true: inner side of the join reads (rows + removed) ≈ leaf count or tree size per batch.

## H3. Dirty leaves: `mtree update` and `mtree table-diff` read the whole leaf level to find a few dirty leaves

- Where: `GetDirtyAndNewBlocks` / `GetDirtyAndNewBlocksExpanded`: `WHERE node_level = 0 AND (dirty = true OR leaf_hash IS NULL)`.
- Hypothesis: there is no index for `dirty OR leaf_hash IS NULL`, so every run reads the whole leaf level (Bitmap Heap Scan on `node_level = 0` + Filter, or Seq Scan), O(leaves) per run, even with one dirty leaf.
- Evidence: 504 leaves, 50 dirty: 50 rows returned, 454 removed by Filter. 3000 leaves with `keep_server_seqscan: true`: Seq Scan.
- Reproduce: tree of 200k leaves, change rows in 1 to 10 leaves, `mtree update`; read buffers of this query.
- Possible fix to test: partial index `ON <tree> (node_position) WHERE node_level = 0 AND (dirty OR leaf_hash IS NULL)`.

## H4. Tree walk in `mtree table-diff` reads a whole level per step (#259)

- Where: `GetNodeChildren`: `WHERE node_level = $1 - 1 AND node_position / 2 = $2`.
- Hypothesis (already filed as #259): `node_position / 2 = $2` is not an index condition, so each step reads the whole child level; a diff with k mismatched leaves costs about O(k × depth × level size).
- Evidence: 2208 calls in one run, each with 2 rows returned and about 400 removed by Filter (whole level).
- Reproduce: tree of 200k leaves, differences in 1, 10, 100 leaves, `mtree table-diff --skip-cdc`; total time of these queries versus the number of mismatched leaves.

## H5. `mtree update --rebalance` on a table with a composite key: Seq Scan of the whole user table per call

- Where: `FindBlocksToMergeExpanded` and `GetBlockWithCountExpanded`, also the `count(*) ... < t1.range_start` subquery for the first leaf.
- Hypothesis: the join condition is `ROW(t2.a, t2.b)::<key composite type> >= t1.range_start AND (ROW(...)::<type> < t1.range_end OR ...)`. A comparison of composite-type values is not a row comparison, so the PK index `(a, b)` cannot serve it. Result: Seq Scan of the user table even with `enable_seqscan = off` (`"Disabled": true`). `FindBlocksToMergeExpanded` does a Nested Loop over all leaves × Materialize(Seq Scan); `GetBlockWithCountExpanded` does one Seq Scan per call.
- Evidence: 412 leaves × 200 990 rows ≈ 83M join filter checks in one `FindBlocksToMergeExpanded`; 28 `GetBlockWithCountExpanded` calls, each a full Seq Scan (Disabled: true). Seen with both configs.
- Reproduce: any table with a two-column key, a few hundred leaves, delete rows to make small leaves, `mtree update --rebalance`. No large tree needed.
- Possible fix to test: compare as rows: `ROW(t2.a, t2.b) >= ROW((t1.range_start).a, (t1.range_start).b)`. Note #258 plans to remove these queries.

## H6. `mtree update --rebalance` on a simple key: index scan from the leaf start to the end of the table (#258)

- Where: `FindBlocksToMerge` and `GetBlockWithCount`.
- Hypothesis (filed as #258): only `t2.k >= t1.range_start` is an index condition; `t2.k < t1.range_end OR t1.range_end IS NULL` is a Filter, so each leaf reads the index to the end of the table: O(leaves × rows).
- Evidence: 500k rows, 504 leaves: one `FindBlocksToMerge` removed 126M rows by Filter; the step took 36 s.
- Reproduce: only to confirm the cost at a larger size; expect quadratic growth. Do not run it on a 200k-leaf tree.

## H7. Every `mtree update` and `mtree table-diff` rebuilds all parent nodes

- Where: `DeleteParentNodes` (`DELETE ... WHERE node_level > 0`) and `BuildParentNodes` (one query per level, each reads the whole level).
- Hypothesis: this is O(tree) per run by design, not a missing index. At 200k leaves it may be the main cost of an update or a diff with few changes.
- Reproduce: tree of 200k leaves, one changed leaf, `mtree update`; share of these two queries in total time.

## H8. Queries with `node_position = ANY($1)` read the whole level when the array is large

- Where: `FindBlocksToSplit*`, `ClearDirtyFlags`, `GetLeafRanges*`, `MarkLeavesDirtyByPositions`.
- Hypothesis: with a few positions the plan uses the PK `(node_level, node_position)`; with many positions it reads the whole level. This is in proportion to the work and is probably fine. Check only that a small array uses the PK at 200k leaves.

## H9. With `keep_server_seqscan: true`, which tree-table queries choose Seq Scan at 100k to 200k leaves

- Hypothesis: at 500 to 3000 leaves almost every tree-table query had a Seq Scan, because the table is small. At 200k leaves the cost model should choose the PK or the leaf index for point queries. List the queries that still choose Seq Scan; each of them is a candidate for H2/H3-like work.

## H10. First and last block of the user table without statistics, with `keep_server_seqscan: true`

- Hypothesis: the reason for #257 (a range with one bound is estimated at 1/3 of the table without statistics, then Seq Scan) also applies to mtree: leaf hash of the first and last leaf in `build`, `update` and diff, and `GetMinKey`/`GetMaxKey`. With the default config (`enable_seqscan = off`) they used the PK. Not tested with `keep_server_seqscan: true` and no statistics.
- Reproduce: load a large table, no ANALYZE, autovacuum off for it, `keep_server_seqscan: true`, `mtree build` and `mtree update`.

## Already confirmed, no stand test needed

- `mtree build --analyse` does not run ANALYZE: #310.
- `mtree build --ranges-file` without `-b` writes block size 10000 into the metadata, so split and merge use a wrong size: #311. Reproduce: `build -b 1000 -w`, `build -R -k <file>`, insert 3000 keys in the last leaf, `update`: no split (with `-b 1000`: 6 new leaves).

## Checked and fine (main d354125, small trees)

- All queries on user tables except H5 and H6 use the PK with both bounds: cutter, leaf hash, first/last leaf, split points, row reads of the diff, `GetMinKey`/`GetMaxKey`.
- `ace_mtree_metadata` and `ace_cdc_metadata`: PK lookups (Seq Scan only with `keep_server_seqscan: true` because the tables have 1 to 2 rows).
- `GetRootNode`, `GetMaxNodeLevel`: index scan without a condition, but they read one row.
