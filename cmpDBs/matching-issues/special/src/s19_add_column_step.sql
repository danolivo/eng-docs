-- Case S19, step 2: see s19_add_column. Run after the first comparison.
\if :n1
ALTER TABLE sp.s19_add_default ADD COLUMN c int NOT NULL DEFAULT 1;
ALTER TABLE sp.s19_drop_column DROP COLUMN extra;
\else
ALTER TABLE sp.s19_add_default ADD COLUMN c int NOT NULL DEFAULT 2;
UPDATE sp.s19_drop_column SET extra = 1 WHERE id IN (3, 4);
ALTER TABLE sp.s19_drop_column DROP COLUMN extra;
UPDATE sp.s19_drop_column SET v = 'changed' WHERE id = 5;
\endif
