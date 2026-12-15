# Test plan for the ACE Merkle tree commands on the pgbench stand

The stand (README.md) gives a database that changes all the time. This plan lists what to check on it: the correctness of the trees under load, and the hypotheses of pgEdge/ace#293 about queries that read too much (H1–H10, from HYPOTHESES.md of 2026-12-04, local run on main d354125), with more items that the stand can check (H11–H20).

## Tools of the stand

| Tool | What it gives |
|---|---|
| `./check.sh` | one short report of the run; last line `CHECK: OK / STARTING / WARN / FAIL` |
| Grafana, row "ACE queries and tree tables" | per ACE statement: shared buffers per call and time per second (pg_stat_statements of the role `ace`); per tree table: rows read by Seq Scan and by index scans, rows, dead rows, minutes since ANALYZE; the same for user tables |
| `./plans.sh on [MS]` / `off` / `reset` / `report` | plans of ACE statements by auto_explain (role `ace` only, JSON, ANALYZE, BUFFERS, settings); the report sums per query the rows that the scan nodes read and flags `SEQ`/`SEQ!` (Seq Scan, `!` = disabled), `FILTER`, `JOINF`, `NOCOND`, `LEAFLVL` (Bitmap Heap Scan on a tree table with only `node_level = 0`) |
| `./scenario.sh NAME` | one step while the run goes on: `analyze-trees`, `autoanalyze-trees on/off`, `update TABLE [--rebalance]`, `diff TABLE`, `rebuild TABLE`, `kill-listen [SIGNAL]`, `pause-listen MIN`, `burst ROWS`, `holes`, `diverge ROWS [NODE]`, `pk-move ROWS [NODE]` |
| `./stop.sh` | final check: `mtree table-diff` and `table-diff` of every table after the subscriptions caught up; `TREE-STALE` when only the trees differ |
| `/var/lib/pgbm/ace/diffs.csv` on ctl | one line per diff: rows found, rows after rerun, time |

**Plan log volume.** With `plans.sh on 0`, the listen of a busy stand logs hundreds of plans per second (locally: about 50 000 plans and 800 MB in 1.5 minutes with a build of 4000 leaves). Keep a window of 2–5 minutes: `plans.sh reset`, `plans.sh on 0`, wait, `plans.sh off`, `plans.sh report`. During a build of a large tree use `plans.sh on 10` or turn plans on after the build. `plans.sh on/off` starts mtree listen again at once (not counted as a restart), because a role setting reaches new sessions only.

## Runs

The settings go to `stand.sh` (scale, statistics of user tables) and `run.sh` (everything else). Between runs: `./stop.sh`, `./reset.sh`, `./stand.sh`, `./run.sh`.

| Run | Settings | For |
|---|---|---|
| R1 base | defaults (`SCALE=10`, ACE block size, `KEEP_SEQSCAN=false`, `TREE_ANALYZE=auto`), one day | correctness under load; H11–H18 scenarios; H6 |
| R2 large tree, no tree statistics | `BLOCK_SIZE=10 TREE_ANALYZE=never` (pgbench_accounts: 100 000 leaves; `SCALE=20` gives 200 000) | H1–H4, H7, H8, H15 |
| R3 as R2 with server seqscan | `BLOCK_SIZE=10 TREE_ANALYZE=never KEEP_SEQSCAN=true` | H2, H3, H9 |
| R4 as R2 with tree statistics | `BLOCK_SIZE=10 TREE_ANALYZE=now` | H1, H2 (the other side) |
| R5 no user statistics | `NO_USER_STATS=1 ./stand.sh`, then `KEEP_SEQSCAN=true ./run.sh` | H10 |
| R6 composite key | any run; `pgbm_pair` (two-column key, `PAIR_WEIGHT=10` percent of the transactions) is always there | H5 |

`BLOCK_SIZE` below 1000 adds `--override-block-size` to `mtree build`. A build of 100 000 leaves under load takes minutes; the first diffs start after it.

## Hypotheses of #293

**H1. Counter update after CDC: leaf lookup reads half of the leaf level per key without tree statistics.** R2: `plans.sh reset; plans.sh on 0`, 3 minutes, `plans.sh off; plans.sh report`. Then `scenario.sh analyze-trees`, and the same window again. Compare the statements `WITH pkeys_to_update AS ...`: read/plan and flag `LEAFLVL`, before and after ANALYZE. Grafana: buffers per call of these statements fall at the moment of ANALYZE; "rows fetched by index scans" of the tree table falls. R4 must look like R2 after ANALYZE from the start. Also after splits: `pgbench_history` grows all the time, so its tree splits leaves during the whole run.

**H2. Counter update: the final UPDATE reads the whole leaf level per batch.** Same windows as H1, statement `UPDATE ... mt SET leaf_hash ... FROM blocks_to_update`: flags `LEAFLVL`/`FILTER` (R2) and `SEQ` (R3), read/plan close to the leaf count. Locally (4000 leaves): flags `FILTER` and `LEAFLVL`, max 4001 rows in a plan.

**H3. Dirty leaves: `mtree update` / `mtree table-diff` read the whole leaf level.** A plan window that covers at least one diff round (`DIFF_INTERVAL`), statement `... WHERE node_level = 0 AND (dirty ... OR leaf_hash IS NULL)`: read/plan ≈ leaf count with few dirty leaves. Also `scenario.sh update pgbench_accounts` with plans on.

**H4. Tree walk in `mtree table-diff` reads a whole level per step (#259).** `scenario.sh diverge 1`, `diverge 10`, `diverge 100` (real differences in 1, 10, 100 leaves of `pgbench_accounts` on n1), each with a plan window over the next diff round, statement `SELECT node_level, node_position, node_hash ... node_position / ? = $?`: flag `FILTER`, plans per diff, rows read per diff. Grafana: time of `mtree table-diff` for `pgbench_accounts` against the number of diverged leaves. Locally: 1822 plans, 3.2M rows read, `FILTER` (whole level per step). The diverged rows heal when pgbench updates them later (the whole row is replicated); `table-repair` with the diff result and `--source-of-truth=n1` heals them at once.

**H5. `mtree update --rebalance` on a composite key: Seq Scan of the user table per call.** `scenario.sh holes` (small leaves in `pgbm_pair`), plans on, `scenario.sh update pgbm_pair --rebalance`, plans off, report: flags `SEQ!:pgbm_pair` and `JOINF` on `FindBlocksToMergeExpanded` / `GetBlockWithCountExpanded`. Note: rebalance runs while listen applies changes to the same tree; check the next diffs and the final check too.

**H6. `--rebalance` on a simple key: index scan from the leaf start to the end of the table (#258).** Only on R1 (100 leaves with the default block size), never on a large tree: plans on, `scenario.sh update pgbench_accounts --rebalance`, report: `FILTER` on `pgbench_accounts`, rows read per plan growing with the leaf position.

**H7. Every `mtree update` / `mtree table-diff` rebuilds all parent nodes.** R2: Grafana "ACE statements: execution time per second": share of `DELETE ... WHERE node_level > 0` and `WITH pairs AS ...` (BuildParentNodes) in the ACE time; plans report: `LEAFLVL` on `WITH pairs AS ...` (locally: 61 plans, 984 rows per plan with 4000 leaves). H15 shows how it grows with the tree.

**H8. `node_position = ANY($1)` reads the whole level for a large array.** R2 plans report: the statements with `= ANY` (`FindBlocksToSplit*`, `ClearDirtyFlags`, `GetLeafRanges*`, `MarkLeavesDirtyByPositions`) must have no flags when the array is small (read/plan close to the array size).

**H9. With `keep_server_seqscan: true`, which tree-table queries choose Seq Scan at 100k–200k leaves.** R3: Grafana "Tree tables: rows read by Seq Scan per second" (`check.sh` warns `seqscan-on-tree`); plans report: all statements with `SEQ:ace_mtree_*`. Each one is a candidate for H2/H3-like work.

**H10. First and last block of the user table without statistics, with `keep_server_seqscan: true`.** R5: Grafana "User tables: minutes since ANALYZE" shows `never`; plans on during the build (`plans.sh on 10` before `run.sh`) and during a diff round; report: `SEQ:pgbench_*` on leaf hash of the first/last leaf and on `GetMinKey`/`GetMaxKey`. Grafana: "User tables: rows read by Seq Scan per second" (pgbench reads by key only, so any Seq Scan here is ACE).

Already confirmed without the stand: #310 (`build --analyse` does not ANALYZE), #311 (`--ranges-file` without `-b` writes block size 10000).

## More items for the stand

**H11. Build under load misses changes (cut point race, #251).** Every run builds under load. Signs: in the final check `TREE-STALE` (the trees differ, the data does not); during the run a non-hot table where the same key is found in diff after diff while table-rerun finds nothing (`diffs.csv`, the result directories in `runs/`). To raise the chance: `scenario.sh rebuild pgbench_accounts` many times on R1.

**H12. `mtree listen` killed with SIGKILL loses no changes.** R1: `scenario.sh kill-listen` several times (the loop starts listen again at the next round). The slot must not confirm changes that listen did not apply. Final check: 0 rows, no `TREE-STALE`.

**H13. A large transaction under listen (#269).** R1: `scenario.sh burst 400000` (one UPDATE of 400 000 accounts on each node). Grafana: ACE slot lag goes up and back to near 0; `check.sh`: no listen restarts; `listen.log` on ctl: no new "Logical replication started" lines (no reconnect loop).

**H14. A tree built again while listen runs.** R1: `scenario.sh rebuild pgbm_pair`. Next diffs of `pgbm_pair` keep finding no rows after rerun; final check 0. Checks that listen follows the new tree (the tracked table list of #250).

**H15. Growth of the trees over a day.** R1 and R2 for 24 hours: `pgbench_history` grows by about 50M rows per day at the default rate, its tree by splits. Grafana: tree rows, `mtree table-diff` time, buffers per call of the ACE statements. Growth faster than the tree is a finding (H7 predicts O(tree) per diff).

**H16. `mtree table-diff` writes to the tree under listen (stale block refresh, #301).** When a diff finds only stale blocks, it refreshes them while listen writes the same tree. Look in the result directories for `stale_blocks_refreshed` in the summary; the final check must still give 0 and no `TREE-STALE`.

**H17. Bloat of the tree tables.** Each counter update writes leaf rows again. Grafana "Tree tables: rows and dead rows": dead rows must stay bounded (autovacuum keeps up) during a day of R1/R2. Locally, with vacuum off, a 8000-row tree had 61 000 dead rows after 2 minutes.

**H18. Bounded drain after a long pause of listen.** R1: `scenario.sh pause-listen 15`. While listen is paused, each diff drains the slot itself; at the default rate the slot of a node gets about 36 000 account updates per minute (its own and the replicated ones), above the escalation threshold of `pgbench_accounts` (1% of 1M rows), so the diffs rehash the whole tree. Grafana: diff time during the pause; after the pause listen takes over again; final check 0.

**H19. Accuracy of a real difference.** `scenario.sh diverge 10`: the next diff of `pgbench_accounts` reports exactly 10 rows (n1/n2 changed), table-rerun confirms them (`check.sh` FAIL `rows-after-rerun(pgbench_accounts)` is expected here); `table-repair` with `--source-of-truth=n1` removes them, or pgbench heals them over time. Locally: 10 diverged rows, `mtree table-diff` found 10.

**H20. A slow catalog query of ACE.** Locally, pg_stat_statements showed an ACE statement on `pg_replication_origin` joined with `pg_subscription` at about 160 ms per call (16 calls). Check on the stand in the panel "ACE statements: execution time per second" what calls it and why it is slow.

**H22. An UPDATE that changes the primary key leaves the old leaf stale.** Found in the code, not checked yet: for an `UpdateMessage` the stream takes the key of `NewTuple` only (`stream.go`, `handleLogical`). When an UPDATE changes the primary key, pgoutput sends the old key in `OldTuple`, but listen does not use it: the leaf that loses the row is not marked dirty and its delete counter does not grow; the new leaf gets an `update`, not an `insert`, so the counters of split and merge are wrong too. When all nodes make the same change, both trees miss it in the same way and no diff shows it. The stand makes the change on one node only, in `pgbm_move`, a table that pgbench never changes (in `pgbm_pair` the old leaf gets dirty from pgbench changes within a minute, which hides the defect: a first try on 2026-12-04 found all 20 rows there): `scenario.sh pk-move 10` moves 10 ids of n1 from the middle of the table to the end, under a replication origin. Then `scenario.sh diff pgbm_move` (listen running) and, after `./stop.sh`, the final check: `table-diff` must find 20 rows (10 old keys only on n2, 10 new keys only on n1). If H22 is true, `mtree table-diff` finds the 10 new keys (their leaf is marked by the new key) and misses the 10 old ones, because the old leaf of n1 is not dirty and keeps the hash that equals the hash on n2. Also check with `mtree update` (bounded drain, no listen): the same code reads the stream. **Confirmed 2026-12-04** (listen running, ACE main d354125): after `pk-move 10`, `table-diff` found 20 rows (node1_only 10, node2_only 10), `mtree table-diff` found 10 (node1_only 10, node2_only 0) — in `scenario.sh diff`, in the next diff of the loop (table-rerun confirmed the 10) and through the HTTP API. A first try in `pgbm_pair` found all 20 rows: pgbench changes in the same leaves made the old leaf dirty before the diff.

## Found on the first GCE run (R1, 2026-12-04, ACE main d354125)

**H21. `mtree listen` does not keep up with 300 tps per node.** Measured on n1 at RATE=300 (two nodes):

- Load on the slot of ACE: about 600 commits per second (300 of pgbench on the node, 300 that the apply worker commits for the other node; the slot of ACE sees both, as it must). WAL: about 0.54 MB/s.
- Listen confirmed 3.5–4.2 MB of WAL per 30 s against 16 MB written: about a quarter of the stream, about 170 source transactions per second. The walsender of ACE stayed in state `catchup`; the lag of the slot grew by about 0.4 MB/s, so with SLOT_WAL_KEEP=20GB the slot would become invalid after about 14 hours. ace on ctl used about 40% of one CPU: the client is not the limit.
- Why: the stream reads the slot in one goroutine and passes each source transaction as one item to one applier goroutine (`stream.go`, `handleLogical`: the commit message makes one `applyItem`; `cdc_flush_batch_size` only splits a large transaction, it never joins small ones). The applier applies the items one after another (`runApplier`), and each item is one tree transaction (`processChanges`): `BEGIN`, one `UpdateMtreeCounters` statement per changed table, `COMMIT`. A pgbench transaction changes four tables (accounts, tellers, branches, history), so one source transaction costs six round trips from ctl to the node and one WAL flush. Nothing overlaps: the next transaction starts after the commit of the previous one.
- Cost of one tree transaction, about 5.9 ms (1 / 170):
  - six round trips: about 0.3–0.5 ms each in the zone (ping 0.48 ms average, `SELECT 1` from psql 0.3–1 ms), about 2.5–3 ms;
  - planning: pg_stat_statements with `track_planning` shows plans = calls for every counter statement, 0.45–0.52 ms of planning and 0.09–0.10 ms of execution per call, so four statements take about 1.9 ms of planning and 0.4 ms of execution; planning is about 80% of the server time of listen;
  - the WAL flush of `COMMIT` (synchronous_commit on, pd-balanced): `pg_test_fsync` gives 0.75 ms for fdatasync.
  The sum is 5.5–6 ms, which matches the measured rate.
- Experiment: `ALTER ROLE ace SET plan_cache_mode = force_generic_plan` and a new listen session: no planning (plans = 0), execution 0.13–0.17 ms per call, and listen confirmed 6.1 MB per 30 s instead of 3.65 MB: about 1.7 times faster, still behind at 600 commits per second. The rest is the round trips and the flush of one commit per source transaction. The setting was reset after the test.
- What would remove the limit, to check in ACE: apply many source transactions in one tree transaction (the applied position is then the end of the last of them), and send the counter statements of one tree transaction in one batch or pipeline; plan the counter statement once (a generic plan, if its plan is good, see H1). With these, the cost per source transaction is a part of one round trip and one flush per batch.
- After the change: RATE=50 per node (100 commits per second in each slot). Check that the ACE slot lag stays flat.
- Research of the plan of the counter update on a tree of 100 000 leaves: `research/FINDINGS.md`. The generic plan uses the primary key there, as the custom plan does; the cost per key is the UPDATE (HOT or not), not the lookup. Filed as pgEdge/ace#313.

**H21 after the fix: R2, 2026-12-07, ACE f756655 (branch issue-315, PR pgEdge/ace#316: many source transactions in one tree transaction, one round trip per batch, window 100 ms).** Clean database (`stop.sh`, `reset.sh`, `stand.sh`), RATE=300 per node, two nodes, default block size, 32 minutes of samples every 30 s (`logs/sample315.sh`, `logs/sample315.log`).

- Listen keeps up. The walsender of ACE was in state `streaming` in all 53 samples of each node (on main: `catchup` all the time). The lag of the ACE slot (current WAL minus `confirmed_flush_lsn`) stayed at 0–4 MB in most samples, which is the WAL of one status interval (at most 10 s); the mean was 3.4 MB in the first half and 4.0 MB in the second half on n1, 4.1 and 4.5 MB on n2. Two short peaks on both nodes at the same time, 20–41 MB at 11:00:50 and 11:16:13, were gone at the next sample; the cause is not known. On main the lag grew by about 0.4 MB/s without end.
- Load on each node: about 624 commits per second in the database (300 of pgbench, 300 of the apply worker, the rest are tree transactions of ACE and the diff loop), so ACE used about 20 tree transactions per second for about 600 source transactions.
- Writes to the tree tables (H17): about 541 updated leaf rows per second per node, that is less than one leaf row per source transaction (on main: one row per changed table, four per pgbench transaction). Dead rows of all tree tables of a node stayed between 16 and about 1950: autovacuum keeps up.
- One deadlock (40P01) of a tree transaction on the tree of `pgbench_accounts` at 11:02:10, tried again by listen and applied on the second attempt; most likely with the rehash of the diff loop on the same tree. Listen had no restarts.
- `mtree table-diff` of `pgbench_accounts` takes about 11 s per round: the whole tree (100 leaves) is dirty every minute and is hashed again. On main at RATE=300 (2026-12-04, 14 h) it was 12 s on average, so no change.
- `pgbench_branches` had two diffs with one row still different after the rerun (11:02, 11:13): a hot row, as in the local runs. 
- Final check after `stop.sh`: `FINAL-CHECK-OK`, 0 rows in `mtree table-diff` and in `table-diff` for all six tables.
- Stand problems seen in this run, fixed on 2026-12-07 after it: (1) with pgEdge/ace#303 a diff with no differences writes no result directory, so `ace-run.sh` found no `manifest.json` and reported `cdc skipped 0`, while listen held the slot all the time; now `ace-run.sh` counts the nodes without own CDC drain from the warning of ACE in the diff log, and `scenario.sh diff` says when there is no result directory. (2) `check.sh` failed with `exporter-down`: postgres_exporter on n1 returned HTTP 500 for every scrape, because the custom query `pgbm_ace_stmt` grouped by queryid and query text, and pg_stat_statements kept the counter update of ACE in several rows with one queryid and texts that differ only in white space, so two series had the same labels; now the query groups by queryid only. The `bgwriter` collector of postgres_exporter 0.11 also logged an error on every scrape on PostgreSQL 18 (the columns moved to pg_stat_checkpointer); it is turned off with `--no-collector.bgwriter`.
- The deadlock at 11:02:10 fell in the time of `mtree table-diff` of `pgbench_accounts` (about 11:02:06–11:02:17). With the slot held by listen, this diff does not drain the CDC but still writes the tree: it hashes the dirty leaves again and clears their dirty flags in one transaction (H16, pgEdge/ace#301), while the tree transaction of listen updates the counters of the same leaves in another order. A diff that does not write the tree under listen (#301), or the ban of parallel ACE commands on one table, removes this deadlock.
- The two `pgbench_branches` rows still different after the rerun are not a fault of the schema: `bench.sql` gives each node its own branches (scale 10, two nodes: five each), so no row is changed on two nodes. At RATE=300 each branch row is updated about 60 times per second on its node, and the diff and the rerun read the two nodes at two moments; a row that changes every few milliseconds differs in most such reads by the replication lag alone. The final check after the stop of the load finds 0 rows.
