-- Case V9: a prepared transaction (two-phase commit) changes rows after the
-- first comparison. Its changes are visible only after COMMIT PREPARED.
-- Stand: tool state between two steps; max_prepared_transactions > 0 on
--        node 2. Three steps.
-- Run:   1. this script on both nodes (the same data), then the first
--           comparison of sp.v09_prepared (ACE: blockmap init, blockmap
--           build --block-size 100, blockmap table-diff);
--        2. v09_prepared_step on each node (it prepares a transaction on
--           node 2), then the second comparison (ACE: blockmap table-diff);
--        3. on node 2: COMMIT PREPARED 'v09_prepared'; then the third
--           comparison (ACE: blockmap table-diff). At the end ROLLBACK
--           PREPARED 'v09_prepared' if step 3 was not run: a prepared
--           transaction holds its locks and the WAL.
-- Expect after step 1 and after step 2: match.
-- Expect after step 3: row 500 changed, row 501 only on node 1, row 2001
--         only on node 2.
DROP TABLE IF EXISTS sp.v09_prepared;
CREATE TABLE sp.v09_prepared (id int PRIMARY KEY, v text);
INSERT INTO sp.v09_prepared SELECT i, 'v' || i FROM generate_series(1, 2000) i;
COMMENT ON TABLE sp.v09_prepared IS 'V9: equal after steps 1 and 2; after COMMIT PREPARED: row 500 changed, row 501 only on node 1, row 2001 only on node 2';
