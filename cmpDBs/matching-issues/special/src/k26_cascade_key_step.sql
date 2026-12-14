-- Case K26, step 2: see k26_cascade_key. Run after the first comparison.
\if :n2
UPDATE sp.k26_parent SET pid = 1005 WHERE pid = 5;
DELETE FROM sp.k26_parent WHERE pid = 7;
\endif
