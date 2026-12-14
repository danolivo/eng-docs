-- Case V8, step 2: see v08_tx_shapes. Run after the first comparison.
\if :n2
-- row 10: a rolled back transaction
BEGIN;
UPDATE sp.v08_shapes SET v = 'rolled back' WHERE id = 10;
ROLLBACK;
-- row 20: a rolled back subtransaction; row 30: changed in the same transaction
BEGIN;
SAVEPOINT a;
DELETE FROM sp.v08_shapes WHERE id = 20;
ROLLBACK TO SAVEPOINT a;
UPDATE sp.v08_shapes SET v = 'changed' WHERE id = 30;
COMMIT;
-- row 40: many updates in one transaction
BEGIN;
UPDATE sp.v08_shapes SET v = 'u1' WHERE id = 40;
UPDATE sp.v08_shapes SET v = 'u2' WHERE id = 40;
UPDATE sp.v08_shapes SET v = 'u3' WHERE id = 40;
COMMIT;
-- row 50: deleted and inserted again with the same values; row 5000: inserted
-- and deleted
BEGIN;
DELETE FROM sp.v08_shapes WHERE id = 50;
INSERT INTO sp.v08_shapes VALUES (50, 'v50');
INSERT INTO sp.v08_shapes VALUES (5000, 'gone');
DELETE FROM sp.v08_shapes WHERE id = 5000;
COMMIT;
-- row 60: deleted and inserted again with another value
BEGIN;
DELETE FROM sp.v08_shapes WHERE id = 60;
INSERT INTO sp.v08_shapes VALUES (60, 'reinserted');
COMMIT;
-- rows 70, 71: keys swapped through a free key
BEGIN;
UPDATE sp.v08_shapes SET id = -1 WHERE id = 70;
UPDATE sp.v08_shapes SET id = 70 WHERE id = 71;
UPDATE sp.v08_shapes SET id = 71 WHERE id = -1;
COMMIT;
-- row 80: its key moved after the last key
UPDATE sp.v08_shapes SET id = 100080 WHERE id = 80;
-- rows 90 and 2001: MERGE
MERGE INTO sp.v08_shapes t
USING (VALUES (90, 'merged'), (2001, 'merged new')) s(id, v) ON t.id = s.id
WHEN MATCHED THEN UPDATE SET v = s.v
WHEN NOT MATCHED THEN INSERT VALUES (s.id, s.v);
-- row 91: INSERT ... ON CONFLICT DO UPDATE
INSERT INTO sp.v08_shapes VALUES (91, 'upserted') ON CONFLICT (id) DO UPDATE SET v = excluded.v;
\endif
