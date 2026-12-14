-- Case V10, step 2: see v10_big_transaction. Run after the first comparison.
\if :n2
DO $$ BEGIN
  EXECUTE format('ALTER DATABASE %I SET logical_decoding_work_mem = %L', current_database(), '64kB');
END $$;
BEGIN;
UPDATE sp.v10_big SET v = 'changed ' || id WHERE id <= 20000;
DELETE FROM sp.v10_big WHERE id BETWEEN 150001 AND 151000;
COMMIT;
\endif
