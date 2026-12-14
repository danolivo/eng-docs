-- Case V8: changes after the first comparison that come in unusual shapes:
-- a transaction that is rolled back, a subtransaction that is rolled back,
-- many updates of one row in one transaction, a row inserted and deleted in
-- one transaction, a row deleted and inserted again with other values, a
-- swap of two keys, a key moved far away, MERGE, and INSERT ... ON CONFLICT.
-- Stand: tool state between two steps. Two steps.
-- Run:   1. this script on both nodes (the same data), then the first
--           comparison of sp.v08_shapes (ACE: blockmap init, blockmap build
--           --block-size 100, blockmap table-diff);
--        2. v08_tx_shapes_step on each node, then the second comparison
--           (ACE: blockmap table-diff).
-- Expect after step 1: match.
-- Expect after step 2: changed: rows 30, 40, 60, 70, 71, 90, 91; only on
--         node 1: row 80; only on node 2: rows 100080, 2001. Rows 10, 20 and
--         50 are equal: their changes were rolled back or cancel out.
DROP TABLE IF EXISTS sp.v08_shapes;
CREATE TABLE sp.v08_shapes (id int PRIMARY KEY, v text);
INSERT INTO sp.v08_shapes SELECT i, 'v' || i FROM generate_series(1, 2000) i;
COMMENT ON TABLE sp.v08_shapes IS 'V8: equal after step 1; after step 2: rows 30, 40, 60, 70, 71, 90, 91 changed, row 80 only on node 1, rows 100080, 2001 only on node 2';
