-- Case T22, step 2: see t22_reg_rename. Run after the first comparison.
\if :n2
ALTER TABLE sp.t22_target RENAME TO t22_target_renamed;
ALTER TYPE sp.t22_kind RENAME TO t22_kind_renamed;
\endif
