-- Case K25: text keys of about 2300 bytes that do not compress, so each key
-- is stored out of line (TOAST) in the row. An UPDATE that does not change
-- the key writes no text of the key into the WAL; a DELETE writes it.
-- Stand: tool state between two steps. Two steps.
-- Run:   1. this script on both nodes (the same data), then the first
--           comparison of sp.k25_toast_key (ACE: blockmap init, blockmap
--           build --block-size 10, blockmap table-diff);
--        2. k25_toast_key_step on each node, then the second comparison
--           (ACE: blockmap table-diff).
-- Expect after step 1: match.
-- Expect after step 2: the rows n = 10, 150 changed; the row n = 70 only on
--         node 1; the row n = 120 only on node 1 and a row with its key and
--         the suffix '-moved' only on node 2. The keys are the same on both
--         nodes; the column n gives the row.
DROP TABLE IF EXISTS sp.k25_toast_key;
CREATE TABLE sp.k25_toast_key (k text PRIMARY KEY, n int NOT NULL, v text);
INSERT INTO sp.k25_toast_key
	SELECT (SELECT string_agg(md5(i::text || '-' || j::text), '') FROM generate_series(1, 72) j), i, 'v' || i
	  FROM generate_series(1, 200) i;
COMMENT ON TABLE sp.k25_toast_key IS 'K25: equal after step 1; after step 2: rows n = 10, 150 changed, n = 70 and n = 120 only on node 1, the moved key of n = 120 only on node 2';
