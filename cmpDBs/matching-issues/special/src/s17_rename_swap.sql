-- Case S17: after the first comparison a table is renamed, and a new table
-- with the same definition and rows takes its old name.
-- Stand: tool state between two steps. Two steps.
-- Run:   1. this script on both nodes (the same data), then the first
--           comparison of sp.s17_swap and sp.s17_moved (ACE: blockmap init,
--           blockmap build --block-size 100 for both tables, blockmap
--           table-diff);
--        2. s17_rename_swap_step on each node, then the second comparison of
--           sp.s17_swap and sp.s17_moved_new (ACE: blockmap table-diff).
-- Expect after step 1: match for both tables.
-- Expect after step 2: sp.s17_swap: row 500 changed, row 1500 only on
--         node 1. sp.s17_moved_new: row 7 changed. sp.s17_swap is a new
--         table on both nodes: a tool that keeps its state by the name of the
--         table and reports a match for it is wrong. A refusal with a clear
--         message about a new or renamed table is right.
DROP TABLE IF EXISTS sp.s17_swap, sp.s17_swap_old, sp.s17_moved, sp.s17_moved_new;
CREATE TABLE sp.s17_swap (id int PRIMARY KEY, v text);
INSERT INTO sp.s17_swap SELECT i, 'v' || i FROM generate_series(1, 2000) i;
CREATE TABLE sp.s17_moved (id int PRIMARY KEY, v text);
INSERT INTO sp.s17_moved SELECT i, 'v' || i FROM generate_series(1, 2000) i;
COMMENT ON TABLE sp.s17_swap IS 'S17: equal after step 1; after step 2 (a new table): row 500 changed, row 1500 only on node 1';
COMMENT ON TABLE sp.s17_moved IS 'S17: equal after step 1; renamed to sp.s17_moved_new by step 2, then row 7 changed';
