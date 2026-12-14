-- Case S18, step 2: see s18_rewrite. Run after the first comparison.
-- The new load of sp.s18_truncate is in the transaction of the TRUNCATE.
-- The changes of sp.s18_unlogged are not in the WAL.
\if :n2
BEGIN;
CREATE TEMP TABLE s18_copy ON COMMIT DROP AS SELECT * FROM sp.s18_truncate;
TRUNCATE sp.s18_truncate;
INSERT INTO sp.s18_truncate
	SELECT id, CASE WHEN id IN (10, 1990) THEN 'reloaded' ELSE v END FROM s18_copy;
COMMIT;
UPDATE sp.s18_vacuum_full SET v = 'changed' WHERE id = 20;
VACUUM FULL sp.s18_vacuum_full;
UPDATE sp.s18_cluster SET v = 'changed' WHERE id = 30;
CLUSTER sp.s18_cluster USING s18_cluster_pkey;
-- A table in a publication cannot become unlogged. Then nothing of this
-- block is done, and the step prints a warning.
DO $$ BEGIN
  ALTER TABLE sp.s18_unlogged SET UNLOGGED;
  UPDATE sp.s18_unlogged SET v = 'changed' WHERE id = 40;
  DELETE FROM sp.s18_unlogged WHERE id = 41;
  INSERT INTO sp.s18_unlogged VALUES (2041, 'new');
  ALTER TABLE sp.s18_unlogged SET LOGGED;
EXCEPTION WHEN invalid_table_definition THEN
  RAISE WARNING 'S18: sp.s18_unlogged was not changed: %', SQLERRM;
END $$;
\endif
