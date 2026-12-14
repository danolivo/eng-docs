-- Case X13, step 2: see x13_session_defaults. Run after the first comparison.
-- The changes are made in a session with the new settings too.
\if :n2
DO $$ BEGIN
  EXECUTE format('ALTER DATABASE %I SET TimeZone = %L', current_database(), 'Asia/Kathmandu');
  EXECUTE format('ALTER DATABASE %I SET DateStyle = %L', current_database(), 'SQL, DMY');
  EXECUTE format('ALTER DATABASE %I SET IntervalStyle = %L', current_database(), 'sql_standard');
  EXECUTE format('ALTER DATABASE %I SET extra_float_digits = %L', current_database(), '-3');
  EXECUTE format('ALTER DATABASE %I SET bytea_output = %L', current_database(), 'escape');
END $$;
SET TimeZone = 'Asia/Kathmandu';
SET DateStyle = 'SQL, DMY';
SET IntervalStyle = 'sql_standard';
SET extra_float_digits = -3;
SET bytea_output = 'escape';
UPDATE sp.x13_tstz SET v = 'changed' WHERE n = 10;
DELETE FROM sp.x13_tstz WHERE n = 20;
INSERT INTO sp.x13_tstz VALUES (timestamptz '2027-03-04 05:06:07.5+00', 1000, 'new');
UPDATE sp.x13_date SET v = 'changed' WHERE n = 10;
DELETE FROM sp.x13_date WHERE n = 20;
INSERT INTO sp.x13_date VALUES (date '2027-03-04', 1000, 'new');
UPDATE sp.x13_interval SET v = 'changed' WHERE n = 10;
DELETE FROM sp.x13_interval WHERE n = 20;
INSERT INTO sp.x13_interval VALUES (interval '1000 days 1.75 seconds', 1000, 'new');
UPDATE sp.x13_float SET v = 'changed' WHERE n = 10;
DELETE FROM sp.x13_float WHERE n = 20;
INSERT INTO sp.x13_float VALUES (1000 / 7.0::float8, 1000, 'new');
UPDATE sp.x13_bytea SET v = 'changed' WHERE n = 10;
DELETE FROM sp.x13_bytea WHERE n = 20;
INSERT INTO sp.x13_bytea VALUES ('\x6b3130303000ff'::bytea, 1000, 'new');
UPDATE sp.x13_money SET v = 'changed' WHERE n = 10;
DELETE FROM sp.x13_money WHERE n = 20;
INSERT INTO sp.x13_money VALUES (1234567.89::numeric::money, 1000, 'new');
\endif
