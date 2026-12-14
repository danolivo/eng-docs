-- Case S17, step 2: see s17_rename_swap. Run after the first comparison.
ALTER TABLE sp.s17_swap RENAME TO s17_swap_old;
CREATE TABLE sp.s17_swap (LIKE sp.s17_swap_old INCLUDING ALL);
INSERT INTO sp.s17_swap SELECT * FROM sp.s17_swap_old;
ALTER TABLE sp.s17_moved RENAME TO s17_moved_new;
\if :n2
UPDATE sp.s17_swap SET v = 'changed' WHERE id = 500;
DELETE FROM sp.s17_swap WHERE id = 1500;
UPDATE sp.s17_moved_new SET v = 'changed' WHERE id = 7;
\endif
