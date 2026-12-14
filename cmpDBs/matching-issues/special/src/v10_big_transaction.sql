-- Case V10: one large transaction after the first comparison. Its changes do
-- not fit into logical_decoding_work_mem, so logical decoding writes them to
-- disk before the commit.
-- Stand: tool state between two steps. Two steps. The step lowers
--        logical_decoding_work_mem for the database of node 2 (ALTER
--        DATABASE); a session that starts later gets the new value.
-- Run:   1. this script on both nodes (the same data), then the first
--           comparison of sp.v10_big (ACE: blockmap init, blockmap build
--           --block-size 1000, blockmap table-diff);
--        2. v10_big_transaction_step on each node, then the second
--           comparison (ACE: blockmap table-diff). At the end on node 2:
--           ALTER DATABASE <name> RESET logical_decoding_work_mem.
-- Expect after step 1: match.
-- Expect after step 2: rows 1 .. 20000 changed, rows 150001 .. 151000 only
--         on node 1. All changes are in one transaction on node 2.
DROP TABLE IF EXISTS sp.v10_big;
CREATE TABLE sp.v10_big (id int PRIMARY KEY, v text);
INSERT INTO sp.v10_big SELECT i, repeat('x', 200) || i FROM generate_series(1, 200000) i;
COMMENT ON TABLE sp.v10_big IS 'V10: equal after step 1; after step 2: rows 1 .. 20000 changed, rows 150001 .. 151000 only on node 1';
