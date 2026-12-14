-- Case S19: a column is added with a default after the first comparison.
-- The default is kept in the catalog, so the rows change their text without
-- a row change in the WAL. The default differs between the nodes.
-- Stand: tool state between two steps. Two steps.
-- Run:   1. this script on both nodes (the same data), then the first
--           comparison of both tables (ACE: blockmap init, blockmap build
--           --block-size 100 for each table, blockmap table-diff);
--        2. s19_add_column_step on each node, then the second comparison
--           (ACE: blockmap table-diff).
-- Expect after step 1: match for both tables.
-- Expect after step 2: sp.s19_add_default: all 2000 rows changed (column c
--         is 1 on node 1 and 2 on node 2). sp.s19_drop_column: row 5
--         changed (the only difference was in the dropped column, and row 5
--         was changed after the drop).
DROP TABLE IF EXISTS sp.s19_add_default, sp.s19_drop_column;
CREATE TABLE sp.s19_add_default (id int PRIMARY KEY, v text);
INSERT INTO sp.s19_add_default SELECT i, 'v' || i FROM generate_series(1, 2000) i;
CREATE TABLE sp.s19_drop_column (id int PRIMARY KEY, v text, extra int);
INSERT INTO sp.s19_drop_column SELECT i, 'v' || i, 0 FROM generate_series(1, 2000) i;
COMMENT ON TABLE sp.s19_add_default IS 'S19: equal after step 1; after step 2: all 2000 rows changed in column c';
COMMENT ON TABLE sp.s19_drop_column IS 'S19: equal after step 1; after step 2: row 5 changed';
