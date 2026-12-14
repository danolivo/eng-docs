-- Case K25, step 2: see k25_toast_key. Run after the first comparison.
\if :n2
UPDATE sp.k25_toast_key SET v = 'changed' WHERE n IN (10, 150);
DELETE FROM sp.k25_toast_key WHERE n = 70;
UPDATE sp.k25_toast_key SET k = k || '-moved' WHERE n = 120;
\endif
