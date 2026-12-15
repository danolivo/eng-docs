# Plan of the counter update of mtree listen

2026-12-04, GCE n1 (e2-standard-2, PostgreSQL 18.7), ACE main d354125. Synthetic trees of 100 000 leaves made by `setup.sql` with the layout of ACE (`t`: integer key; `t50`: the same with fillfactor 50; `tc`: two-column key as a composite type). `gen.py` writes `run.sql`, `parse.py` reads its output. Each case: `PREPARE`, three runs of `EXPLAIN (ANALYZE, BUFFERS) EXECUTE`, each in its own rolled back transaction and with a `VACUUM` after it; the median is shown. `enable_seqscan = off`, as ACE sets it.

Statements: `V0` is the statement of ACE (text arrays, a cast per element, the leaf of each key by a LATERAL `ORDER BY range_start DESC LIMIT 1` on the leaf index, `GROUP BY` leaf, `UPDATE ... FROM`). `V1` takes a typed key array and gives the leaves to the `UPDATE` as `node_position = ANY (ARRAY(SELECT ...))` on the primary key. `S0` is the lookup of `V0` without the `UPDATE`.

| table | keys | V0 custom: plan / exec ms | V0 generic: plan / exec ms | µs per key | buffers | plan |
|---|---|---|---|---|---|---|
| t | 1 | 0.47 / 0.37 | 0.04 / 0.22 | 220 | 19 | Nested Loop: leaf index probe, PK probe |
| t | 10 | 0.47 / 0.60 | 0.06 / 0.39 | 39 | 199 | same |
| t | 100 | 0.55 / 3.4 | 0.61 / 2.5 | 25 | 2 000 | same |
| t | 1 000 | 1.1 / 43 | 1.2 / 41 | 41 | 19 700 | same |
| t | 10 000 | 5.2 / 486 | 3.9 / 458 | 46 | 155 700 | same |
| t50 | 1 000 | 0.8 / 23 | 1.1 / 24 | 23 | 9 800 | same |
| t50 | 10 000 | 3.7 / 258 | 6.1 / 250 | 25 | 89 800 | same |
| tc | 1 000 | 1.3 / 120 | 1.4 / 104 | 104 | 21 800 | same |
| tc | 10 000 | 6.3 / 904 | 5.1 / 886 | 89 | 176 100 | same |

Lookup only (`S0`): `t` 12–14 µs and 3 buffers per key; `tc` 45–55 µs and 4 buffers per key.

What this shows:

1. **At a large tree the generic plan is the plan we want.** It is the same as the custom plan: for each key one probe of the leaf index `(range_start, node_position) WHERE node_level = 0`, then one probe of the primary key `(node_level, node_position)` for each changed leaf. The generic plan assumes about 10 keys, and with 100 000 leaves a Nested Loop over the primary key is cheaper than reading the leaf level, so it keeps the primary key. Only on a small tree (100 leaves, stand) the generic plan reads the whole leaf level with a Hash Join; that costs nothing there.
2. **`V1` (`node_position = ANY (ARRAY(...))`) gives nothing**: one ScalarArrayOp scan of the primary key instead of probes, the same time and buffers. The primary key is already used by `V0`.
3. **The planning time per call is the cost to remove.** With one key per statement (the listen of today) planning is 0.3–0.6 ms and execution 0.1–0.4 ms; the generic plan takes 0.01–0.06 ms to "plan". With batches of 100 and more keys planning is small next to execution. The plan cache chooses the custom plan for one key (custom cost 9.6 against generic 96); for 10 and more keys the costs meet, so batching alone moves the plan cache to the generic plan. `SET LOCAL plan_cache_mode = force_generic_plan` in the tree transaction makes it sure for the small tables too.
4. **A typed key array does not change the plan.** The cast per element of a text array is a small part of the lookup.
5. **The cost of a key is the UPDATE, not the lookup**: lookup 12–14 µs, the whole statement 40–46 µs per key with fillfactor 100. With fillfactor 50 it is 23–25 µs and half the buffers: the updated leaf rows stay on their page (HOT update), and no new entries go to the two indexes. A tree made by `mtree build` is packed (fillfactor 100), so until vacuum has made room, each update of a leaf row is a non-HOT update. On the small trees of the stand 98–100% of the updates are HOT already (`pg_stat_user_tables`). Proposal: create the tree tables with a lower fillfactor, for example 70.
6. **A composite key costs 2–4 times more**: the leaf index is on a composite type, and each comparison is a record comparison through the type functions (lookup 45–55 µs per key against 12–14). Separate bound columns per key column with a row comparison `(range_start_a, range_start_b) <= ($1, $2)` would let the btree compare the columns directly (see the "no key type" option of pgEdge/ace#222).

For the design of batching in listen: at the default stand rate (600 source transactions per second in a slot, four tables each) a batch of 100 ms has about 60 keys per table before deduplication; with the numbers above that is about 2–3 ms of server time per table and batch, so one backend is busy about 10% of the time.
