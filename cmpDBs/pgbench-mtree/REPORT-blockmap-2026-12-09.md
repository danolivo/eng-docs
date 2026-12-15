# blockmap on the pgbench stand, 2026-12-09

ACE main bc07246 (v1.5.1-415, the three #320 commits). GCE, 2 nodes + ctl, e2-standard-2, PostgreSQL 18, SCALE 10, `ACE_MODE=blockmap`, default block size 10000 unless said. Data of the run: `logs/blockmap-run-2026-12-09-ace-data.tgz` (diffs*.csv, blocks*.csv, logs of the ACE loop), phase times in `logs/phases.txt`, summaries made with `vm/window.sh`.

## Verdict

- Correctness: no wrong result in any phase. The final check after the stop compared every table through the block lists (no whole-table fallback) and got the same rows as the full table-diff: `pgbench_accounts` 44 blocks / 44 rows (injected by `diverge`), `pgbm_move` 2 blocks / 40 rows (injected by `pk-move 20`), all other tables 0. No BLOCKMAP-STALE, no MISMATCH.
- `pk-move 20` under a running listen was found through 2 blocks with exactly 40 rows; `diverge 50` was found and then healed by pgbench updates (50, 49, 48, 46 rows).
- No errors, deadlocks or busy-table refusals with 3 parallel table-diff loops next to the ACE loop and a listen that rehashes every second (177 + 25 diffs).
- `kill -9` of listen, a 2-minute pause of listen and `blockmap build` of `pgbench_history` under a running listen all worked as designed (build: 43 s, catch-up of the new table 4 s; during the build the diff of that table fell back to a whole-table diff).
- blockmap listen keeps up with the load better than native logical replication at every rate: listen is not the bottleneck on this stand.

## Phases

Rate is per node (0 = no limit, 8 clients). Lags are maxima in the window. Diff times are averages of table-diff in the ACE loop; "full" = table-diff compared the whole table.

| Phase | Listen | tps/node | Node CPU | Replay lag | Sub slot lag | blockmap slot lag | accounts diff | history diff |
|---|---|---|---|---|---|---|---|---|
| A100 | default (10 s / 1000) | 99 | 34% | 0.01 s | 0.01 MB | 2.9 MB | 2.2 s full | 0.8 s |
| A300 | default | 298 | 66% | 0.01 s | 0.01 MB | 5.5 MB | 3.4 s full | 1.6 s |
| A600 | default | 599 | 89% | 0.9 s | 1.3 MB | 100 MB | 10.9 s full | 5.3 s |
| A1000 | default | 998 | 99% | 16 s | 36 MB | 33 MB | 31 s full | 14 s |
| A1000, 5 min later | default | 1006 | 99.5% | 31 s | 130 MB | 35 MB | 47 s full | 22 s |
| A0 | default | ~1315 | 100% | 24 s | 453 MB | 200 MB | 150 s full | 39 s |
| B300 | rehash off (batch 1, 1 h) | 300 | 63% | 0.01 s | 0.03 MB | 118 MB | 4.4 s full | 2.6 s |
| Bmax | rehash off | ~1500 | 100% | 19 s | 267 MB | 36 MB | 65 s full | – |
| C300 | rehash 1 s, diffs back to back | 300 | 94% | 0.01 s | 0.12 MB | 12 MB at end | 4.7 s full | 4.7 s |
| C300 + diff-storm ×3 | rehash 1 s | 300 | 98% | 0.9 s | 0.44 MB | 49 MB | 16 s full | 6.8 s |
| Cmax | rehash 1 s | ~1190 | 100% | 22 s | 336 MB | 133 MB | 104 s full | 12 s |
| D300 | no listen, diffs back to back | 299 | 68% | 0.02 s | 0.02 MB | 15 MB | 3.5 s full | 4.6 s |
| Dmax | no listen | ~1350 | 99.5% | 25 s | 312 MB | 510 MB | 87 s full | – (move: 110 s) |
| S50 | rehash 1 s / 2000, block size 100 | 50 | 49% | 0.02 s | 0.01 MB | 21 MB | 4.3 s, ≤ 53 blocks | 2.9 s |

With listen running every diff of a table that used the block list ends with exit code 3 (incomplete: listen holds the slot); without listen (D) all 104 diffs ended with 0.

## Findings

1. **A table with spread updates is always dirty with 10000-row blocks.** pgbench updates random accounts: at 100 tps per node 103 blocks of `pgbench_accounts` were 96–99% dirty all the time, and the same for `branches`, `tellers` and `pgbm_pair`. table-diff then hits `MaxDirtyPct` (30%) and compares the whole table — correct, but the block list gives nothing. With 100-row blocks at 50 tps (S50) only ~1% of 10003 blocks were dirty (max 12% after the build) and table-diff compared ≤ 53 blocks. On a 1M-row table in memory this was still slower than the whole-table diff (4.3 s against 2.2 s); the gain must come on larger tables. The docs could say that the block size must fit the write pattern.
2. **The last block of an append-only table grows without limit.** The last block of `pgbench_history` takes every row inserted after the build, so it is always the one block that differs and its diff time grows with the table: 0.8 → 1.6 → 5.3 → 14 → 39 s over 30 minutes. Its rehash grows too (pg_stat_statements on n1: one block hash of 424 ms per call after 15 min, 1080 ms per call later). The rehash holds `FOR UPDATE` on the block row for the whole hash, and the mark statement of listen (one transaction per batch, all tables) waits for it, so listen stalls for the time of the tail hash. The wait itself is needed (a mark that comes during the hash must survive), but the tail block needs a bound, for example a split of the last block when it grows past the block size.
3. **Listen rehash costs CPU on hot tables for nothing.** A block of a hot table becomes dirty again right after its rehash. At 300 tps, rehash every 1 s raised node CPU from 63–66% to 93–95% (C300 against A300/B300). At saturation listen with rehash lagged up to 200 MB (A0), without rehash 36 MB (Bmax); single runs, so treat as a direction. An idea: rehash only blocks that stayed clean of marks for some time.
4. **listen cannot run without rehash.** `--rehash-batch 0` is refused ("the rehash batch and the rehash interval must be positive"); the stand used `--rehash-batch=1 --rehash-interval=1h` instead. Question: should 0 mean "no rehash in listen"?
5. **Without listen the first diff pays for the whole slot.** At 300 tps the back-to-back diffs kept the slot within 15 MB and every result was complete. At saturation only the slow diffs read the slot: 510 MB behind, and a diff of the cold `pgbm_move` took 110 s, almost all of it reading the slot.
6. **Native logical replication is the first thing to fall behind**, at about 1000 tps per node on these VMs (CPU 99–100%); the blockmap slot stayed lower and came back.
7. Small: a 10-row table (`pgbench_branches`) and a 100-row table get 9 blocks each (parts of the slicer plan); harmless.
8. Small: the block table of `pgbench_accounts` (105 rows) got 393k updates in 25 minutes (91% HOT, 1.2 MB): the mark sets `dirty = true` again on dirty blocks. Needed by the lock scheme, cost is small.

## Stand changes made for this run

- `vm/ace-run.sh`: exit code 3 is counted as incomplete, not as an error; the blockmap warning "another process reads slot" gives `cdc_skipped_nodes`; `LISTEN=0` (no listen) and `LISTEN_ARGS` (commas work as spaces); a sampler of dirty blocks every `BLOCKS_SAMPLE` s to `blocks.csv` and `ace-blocks.prom`.
- `vm/check.sh`: exit code 3 is not an error, shows dirty blocks; `listen-down` only with `LISTEN=1`.
- `vm/scenario.sh`: `update` and `rebuild` for blockmap (rebuild pauses listen when build waits for the slot), `diff-storm SECONDS PAR [TABLES]`; `wait $(jobs -p)` instead of a plain `wait` (in bash 5.1+ a plain wait also waits for the `tee` of `exec` and never returns).
- `rate.sh` (new): change the rate while the run goes on; `vm/window.sh` (new): summary of one time window.
- `logs/series.sh`, `logs/catchup.sh`: the driver of this series (a new run waits until the subscriptions have caught up).
