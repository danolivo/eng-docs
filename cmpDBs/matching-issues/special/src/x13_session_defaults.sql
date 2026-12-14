-- Case X13: after the first comparison node 2 gets other defaults for the
-- output settings of its database, and rows with keys of the types whose
-- text depends on them change. A tool that reads changes in a session with
-- these defaults (for example, from logical decoding) gets the keys in
-- another text form.
-- Stand: tool state between two steps. Two steps. The step changes
--        database settings of node 2 (ALTER DATABASE); a session that
--        starts later gets the new values.
-- Run:   1. this script on both nodes (the same data), then the first
--           comparison of the six tables (ACE: blockmap init, blockmap build
--           --block-size 10 for each table, blockmap table-diff);
--        2. x13_session_defaults_step on each node, then the second
--           comparison (ACE: blockmap table-diff). At the end on node 2:
--           ALTER DATABASE <name> RESET ALL.
-- Expect after step 1: match for all tables.
-- Expect after step 2, for each table: the row with n = 10 changed, the row
--         with n = 20 only on node 1, one new row with n = 1000 only on
--         node 2. The text rule uses its own fixed settings, so the new
--         defaults of node 2 do not change the expected text.
DROP TABLE IF EXISTS sp.x13_tstz, sp.x13_date, sp.x13_interval, sp.x13_float, sp.x13_bytea, sp.x13_money;
CREATE TABLE sp.x13_tstz (k timestamptz PRIMARY KEY, n int, v text);
CREATE TABLE sp.x13_date (k date PRIMARY KEY, n int, v text);
CREATE TABLE sp.x13_interval (k interval PRIMARY KEY, n int, v text);
CREATE TABLE sp.x13_float (k float8 PRIMARY KEY, n int, v text);
CREATE TABLE sp.x13_bytea (k bytea PRIMARY KEY, n int, v text);
CREATE TABLE sp.x13_money (k money PRIMARY KEY, n int, v text);
INSERT INTO sp.x13_tstz SELECT timestamptz '2026-01-01 00:00:00+00' + i * interval '1 hour 1.5 seconds', i, 'v' FROM generate_series(1, 100) i;
INSERT INTO sp.x13_date SELECT date '2026-01-01' + i * 3, i, 'v' FROM generate_series(1, 100) i;
INSERT INTO sp.x13_interval SELECT i * interval '1 day 2 hours 3.25 seconds', i, 'v' FROM generate_series(1, 100) i;
INSERT INTO sp.x13_float SELECT i / 7.0::float8, i, 'v' FROM generate_series(1, 100) i;
INSERT INTO sp.x13_bytea SELECT convert_to('k' || i, 'UTF8') || '\x00ff'::bytea, i, 'v' FROM generate_series(1, 100) i;
INSERT INTO sp.x13_money SELECT (i * 1234.56)::numeric::money, i, 'v' FROM generate_series(1, 100) i;
COMMENT ON TABLE sp.x13_tstz IS 'X13: equal after step 1; after step 2: n = 10 changed, n = 20 only on node 1, n = 1000 only on node 2';
COMMENT ON TABLE sp.x13_date IS 'X13: equal after step 1; after step 2: n = 10 changed, n = 20 only on node 1, n = 1000 only on node 2';
COMMENT ON TABLE sp.x13_interval IS 'X13: equal after step 1; after step 2: n = 10 changed, n = 20 only on node 1, n = 1000 only on node 2';
COMMENT ON TABLE sp.x13_float IS 'X13: equal after step 1; after step 2: n = 10 changed, n = 20 only on node 1, n = 1000 only on node 2';
COMMENT ON TABLE sp.x13_bytea IS 'X13: equal after step 1; after step 2: n = 10 changed, n = 20 only on node 1, n = 1000 only on node 2';
COMMENT ON TABLE sp.x13_money IS 'X13: equal after step 1; after step 2: n = 10 changed, n = 20 only on node 1, n = 1000 only on node 2';
