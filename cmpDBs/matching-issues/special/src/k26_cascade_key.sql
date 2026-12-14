-- Case K26: the keys of a child table change through ON UPDATE CASCADE and
-- its rows go through ON DELETE CASCADE: the statements name only the parent
-- table.
-- Stand: tool state between two steps. Two steps.
-- Run:   1. this script on both nodes (the same data), then the first
--           comparison of both tables (ACE: blockmap init, blockmap build
--           --block-size 10 for each table, blockmap table-diff);
--        2. k26_cascade_key_step on each node, then the second comparison
--           (ACE: blockmap table-diff).
-- Expect after step 1: match for both tables.
-- Expect after step 2: sp.k26_parent: parents 5 and 7 only on node 1,
--         parent 1005 only on node 2. sp.k26_child: the 3 rows of parent 5
--         and the 3 rows of parent 7 only on node 1, the 3 rows of parent
--         1005 only on node 2.
DROP TABLE IF EXISTS sp.k26_child, sp.k26_parent;
CREATE TABLE sp.k26_parent (pid int PRIMARY KEY, v text);
CREATE TABLE sp.k26_child (pid int REFERENCES sp.k26_parent ON UPDATE CASCADE ON DELETE CASCADE,
	n int, v text, PRIMARY KEY (pid, n));
INSERT INTO sp.k26_parent SELECT i, 'p' || i FROM generate_series(1, 100) i;
INSERT INTO sp.k26_child SELECT p, n, 'c' || p || '.' || n FROM generate_series(1, 100) p, generate_series(1, 3) n;
COMMENT ON TABLE sp.k26_parent IS 'K26: equal after step 1; after step 2: parents 5, 7 only on node 1, parent 1005 only on node 2';
COMMENT ON TABLE sp.k26_child IS 'K26: equal after step 1; after step 2: 6 rows (parents 5, 7) only on node 1, 3 rows (parent 1005) only on node 2';
