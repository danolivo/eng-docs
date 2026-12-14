-- Case S20: the replica identity of a table changes after the first
-- comparison, and rows are deleted and updated. With FULL the WAL holds the
-- whole old row. With USING INDEX on a unique index of another column it
-- holds that column of the old row, not the primary key.
-- Stand: tool state between two steps. Two steps.
-- Run:   1. this script on both nodes (the same data), then the first
--           comparison of both tables (ACE: blockmap init, blockmap build
--           --block-size 100 for each table, blockmap table-diff);
--        2. s20_replica_identity_step on each node, then the second
--           comparison (ACE: blockmap table-diff).
-- Expect after step 1: match for both tables.
-- Expect after step 2: sp.s20_full: row 100 only on node 1, row 200
--         changed. sp.s20_other_index: rows 300 and 401 only on node 1, row
--         4010 only on node 2 (the key of row 401 changed), row 400 changed.
--         A tool that cannot follow these changes must say so; a match is
--         wrong.
DROP TABLE IF EXISTS sp.s20_full, sp.s20_other_index;
CREATE TABLE sp.s20_full (id int PRIMARY KEY, v text);
INSERT INTO sp.s20_full SELECT i, 'v' || i FROM generate_series(1, 2000) i;
CREATE TABLE sp.s20_other_index (id int PRIMARY KEY, code text NOT NULL UNIQUE, v text);
INSERT INTO sp.s20_other_index SELECT i, 'c' || i, 'v' || i FROM generate_series(1, 2000) i;
COMMENT ON TABLE sp.s20_full IS 'S20: equal after step 1; after step 2: row 100 only on node 1, row 200 changed';
COMMENT ON TABLE sp.s20_other_index IS 'S20: equal after step 1; after step 2: rows 300, 401 only on node 1, row 4010 only on node 2, row 400 changed';
