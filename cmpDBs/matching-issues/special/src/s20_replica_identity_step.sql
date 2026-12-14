-- Case S20, step 2: see s20_replica_identity. Run after the first comparison.
\if :n2
ALTER TABLE sp.s20_full REPLICA IDENTITY FULL;
DELETE FROM sp.s20_full WHERE id = 100;
UPDATE sp.s20_full SET v = 'changed' WHERE id = 200;
ALTER TABLE sp.s20_other_index REPLICA IDENTITY USING INDEX s20_other_index_code_key;
DELETE FROM sp.s20_other_index WHERE id = 300;
UPDATE sp.s20_other_index SET v = 'changed' WHERE id = 400;
UPDATE sp.s20_other_index SET id = 4010 WHERE id = 401;
\endif
