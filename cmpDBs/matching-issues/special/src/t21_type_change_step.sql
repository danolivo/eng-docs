-- Case T21, step 2: see t21_type_change. Run after the first comparison.
\if :n2
ALTER TYPE sp.t21_level RENAME VALUE 'high' TO 'peak';
ALTER TYPE sp.t21_pair ADD ATTRIBUTE c int;
\endif
