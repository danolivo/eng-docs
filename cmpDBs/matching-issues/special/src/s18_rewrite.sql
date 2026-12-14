-- Case S18: the rows of a table change by a command that rewrites the table
-- or bypasses the row changes of the WAL: TRUNCATE and a new load, VACUUM
-- FULL, CLUSTER, and changes made while the table is unlogged.
-- Stand: tool state between two steps. Two steps.
-- Run:   1. this script on both nodes (the same data), then the first
--           comparison of the four tables (ACE: blockmap init, blockmap
--           build --block-size 100 for each table, blockmap table-diff);
--        2. s18_rewrite_step on each node, then the second comparison (ACE:
--           blockmap table-diff).
-- Expect after step 1: match for all four tables.
-- Expect after step 2: sp.s18_truncate: rows 10, 1990 changed.
--         sp.s18_vacuum_full: row 20 changed. sp.s18_cluster: row 30
--         changed. sp.s18_unlogged: row 40 changed, row 41 only on node 1,
--         row 2041 only on node 2 (all three changes were made while the
--         table was unlogged on node 2, so they are not in the WAL). A table
--         in a publication cannot become unlogged; if the tool put it into
--         one, the step leaves this table as it is (with a warning), and the
--         right result for it is a match.
DROP TABLE IF EXISTS sp.s18_truncate, sp.s18_vacuum_full, sp.s18_cluster, sp.s18_unlogged;
CREATE TABLE sp.s18_truncate (id int PRIMARY KEY, v text);
CREATE TABLE sp.s18_vacuum_full (id int PRIMARY KEY, v text);
CREATE TABLE sp.s18_cluster (id int PRIMARY KEY, v text);
CREATE TABLE sp.s18_unlogged (id int PRIMARY KEY, v text);
INSERT INTO sp.s18_truncate SELECT i, 'v' || i FROM generate_series(1, 2000) i;
INSERT INTO sp.s18_vacuum_full SELECT i, 'v' || i FROM generate_series(1, 2000) i;
INSERT INTO sp.s18_cluster SELECT i, 'v' || i FROM generate_series(1, 2000) i;
INSERT INTO sp.s18_unlogged SELECT i, 'v' || i FROM generate_series(1, 2000) i;
COMMENT ON TABLE sp.s18_truncate IS 'S18: equal after step 1; after step 2: rows 10, 1990 changed';
COMMENT ON TABLE sp.s18_vacuum_full IS 'S18: equal after step 1; after step 2: row 20 changed';
COMMENT ON TABLE sp.s18_cluster IS 'S18: equal after step 1; after step 2: row 30 changed';
COMMENT ON TABLE sp.s18_unlogged IS 'S18: equal after step 1; after step 2: row 40 changed, row 41 only on node 1, row 2041 only on node 2';
