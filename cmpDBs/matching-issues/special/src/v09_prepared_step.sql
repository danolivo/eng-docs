-- Case V9, step 2: see v09_prepared. Run after the first comparison.
\if :n2
BEGIN;
UPDATE sp.v09_prepared SET v = 'changed' WHERE id = 500;
DELETE FROM sp.v09_prepared WHERE id = 501;
INSERT INTO sp.v09_prepared VALUES (2001, 'new');
PREPARE TRANSACTION 'v09_prepared';
\endif
