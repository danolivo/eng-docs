-- Case T21: the text of stored values changes on one node, with no change of
-- a row and no change of the table definition: only the column types change.
-- Stand: any two databases. For a tool that keeps its own state about a table
--        (ACE: mtree), the stand of V3. Two steps.
-- Run:   1. this script on both nodes (the same data), then the first
--           comparison of both tables (ACE: mtree init, mtree build for
--           sp.t21_enum_label and sp.t21_comp_attr, mtree table-diff);
--        2. t21_type_change_step on each node (it changes node 2 only), then
--           the second comparison (ACE: mtree update and mtree table-diff).
-- Expect after step 1: match for both tables.
-- Expect after step 2: sp.t21_enum_label: rows 2, 4, 6 changed by text
--         (high / peak); sp.t21_comp_attr: rows 1, 2, 3 changed by text
--         ((1,a) / (1,a,)). A tool that keeps the hashes of step 1 and
--         reports a match is wrong.
DROP TABLE IF EXISTS sp.t21_enum_label, sp.t21_comp_attr;
DROP TYPE IF EXISTS sp.t21_level, sp.t21_pair;
CREATE TYPE sp.t21_level AS ENUM ('low', 'high');
CREATE TYPE sp.t21_pair AS (a int, b text);
CREATE TABLE sp.t21_enum_label (id int PRIMARY KEY, l sp.t21_level);
CREATE TABLE sp.t21_comp_attr (id int PRIMARY KEY, p sp.t21_pair);
INSERT INTO sp.t21_enum_label
	SELECT i, CASE WHEN i % 2 = 0 THEN 'high' ELSE 'low' END::sp.t21_level FROM generate_series(1, 6) i;
INSERT INTO sp.t21_comp_attr VALUES (1, ROW(1, 'a')), (2, ROW(2, 'b')), (3, ROW(3, NULL));
COMMENT ON TABLE sp.t21_enum_label IS 'T21: equal after step 1; after step 2: rows 2, 4, 6 changed by text';
COMMENT ON TABLE sp.t21_comp_attr IS 'T21: equal after step 1; after step 2: rows 1, 2, 3 changed by text';
