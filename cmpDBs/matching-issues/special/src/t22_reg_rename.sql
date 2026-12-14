-- Case T22: columns of the types regclass and regtype hold OIDs, but their
-- text is the name of the object. A rename of the object on one node changes
-- the text of the rows with no change of a row. One table has such a key.
-- Stand: tool state between two steps. Two steps.
-- Run:   1. this script on both nodes (the same data), then the first
--           comparison of both tables (ACE: blockmap init, blockmap build
--           --block-size 2 for each table, blockmap table-diff);
--        2. t22_reg_rename_step on each node, then the second comparison
--           (ACE: blockmap table-diff).
-- Expect after step 1: match for both tables.
-- Expect after step 2: sp.t22_reg_value: rows 1 and 3 changed by text
--         (sp.t22_target / sp.t22_target_renamed, sp.t22_kind /
--         sp.t22_kind_renamed). sp.t22_reg_key: by text the key
--         sp.t22_target only on node 1 and sp.t22_target_renamed only on
--         node 2; by the operator = row 'sp.t22_target' is the same row on
--         both nodes and equal.
DROP TABLE IF EXISTS sp.t22_reg_value, sp.t22_reg_key, sp.t22_target, sp.t22_target_renamed,
	sp.t22_other1, sp.t22_other2, sp.t22_other3;
DROP TYPE IF EXISTS sp.t22_kind, sp.t22_kind_renamed;
CREATE TABLE sp.t22_target (id int);
CREATE TABLE sp.t22_other1 (id int);
CREATE TABLE sp.t22_other2 (id int);
CREATE TABLE sp.t22_other3 (id int);
CREATE TYPE sp.t22_kind AS ENUM ('a');
CREATE TABLE sp.t22_reg_value (id int PRIMARY KEY, r regclass, t regtype);
INSERT INTO sp.t22_reg_value VALUES
	(1, 'sp.t22_target', 'int4'), (2, 'sp.t22_other1', 'text'), (3, 'sp.t22_other2', 'sp.t22_kind'), (4, 'sp.t22_other3', 'int8');
CREATE TABLE sp.t22_reg_key (r regclass PRIMARY KEY, v text);
INSERT INTO sp.t22_reg_key VALUES
	('sp.t22_target', 'target'), ('sp.t22_other1', 'o1'), ('sp.t22_other2', 'o2'), ('sp.t22_other3', 'o3');
COMMENT ON TABLE sp.t22_reg_value IS 'T22: equal after step 1; after step 2: rows 1, 3 changed by text';
COMMENT ON TABLE sp.t22_reg_key IS 'T22: equal after step 1; after step 2 by text: key sp.t22_target only on node 1, sp.t22_target_renamed only on node 2';
