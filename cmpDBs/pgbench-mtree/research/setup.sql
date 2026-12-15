-- Synthetic Merkle tree tables with the layout of ACE (main d354125), for
-- plan research of the counter update of mtree listen. psql variable L:
-- number of leaves (default 100000). Keys 1 .. 10 * L, ten per leaf.
--   psql -d bench -v L=100000 -f setup.sql
\if :{?L}
\else
\set L 100000
\endif
DROP SCHEMA IF EXISTS pgbm_research CASCADE;
CREATE SCHEMA pgbm_research;
SET search_path = pgbm_research;

CREATE TABLE t (
    node_level integer NOT NULL,
    node_position bigint NOT NULL,
    range_start integer,
    range_end integer,
    leaf_hash bytea,
    node_hash bytea,
    dirty boolean DEFAULT false,
    inserts_since_tree_update bigint DEFAULT 0,
    deletes_since_tree_update bigint DEFAULT 0,
    last_modified timestamptz DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (node_level, node_position)
);
CREATE INDEX t_leaf_idx ON t (range_start, node_position) WHERE node_level = 0;

CREATE TYPE kt AS (k1 integer, k2 integer);
CREATE TABLE tc (LIKE t INCLUDING DEFAULTS);
ALTER TABLE tc ALTER COLUMN range_start TYPE kt USING NULL, ALTER COLUMN range_end TYPE kt USING NULL;
ALTER TABLE tc ADD PRIMARY KEY (node_level, node_position);
CREATE INDEX tc_leaf_idx ON tc (range_start, node_position) WHERE node_level = 0;

-- leaves: leaf p holds keys 10p+1 .. 10p+10; the last leaf has no end
INSERT INTO t (node_level, node_position, range_start, range_end, leaf_hash, node_hash)
SELECT 0, p, 10 * p + 1, CASE WHEN p < :L - 1 THEN 10 * (p + 1) + 1 END,
       decode(md5(p::text), 'hex'), decode(md5(p::text), 'hex')
FROM generate_series(0, :L - 1) p;
INSERT INTO tc (node_level, node_position, range_start, range_end, leaf_hash, node_hash)
SELECT 0, p, ROW(10 * p + 1, 1)::kt, CASE WHEN p < :L - 1 THEN ROW(10 * (p + 1) + 1, 1)::kt END,
       decode(md5(p::text), 'hex'), decode(md5(p::text), 'hex')
FROM generate_series(0, :L - 1) p;

-- parent levels, as build makes them
DO $$
DECLARE lvl int := 0; n bigint;
BEGIN
    LOOP
        SELECT count(*) INTO n FROM pgbm_research.t WHERE node_level = lvl;
        EXIT WHEN n <= 1;
        INSERT INTO pgbm_research.t (node_level, node_position, node_hash)
            SELECT lvl + 1, node_position / 2, decode(md5(string_agg(node_position::text, ',')), 'hex')
            FROM pgbm_research.t WHERE node_level = lvl GROUP BY node_position / 2;
        INSERT INTO pgbm_research.tc (node_level, node_position, node_hash)
            SELECT node_level, node_position, node_hash FROM pgbm_research.t WHERE node_level = lvl + 1;
        lvl := lvl + 1;
    END LOOP;
END $$;
-- the same leaves with fillfactor 50: room on every page for HOT updates
CREATE TABLE t50 (LIKE t INCLUDING ALL) WITH (fillfactor = 50);
INSERT INTO t50 SELECT * FROM t;
ANALYZE t, tc, t50;
SELECT 't' AS tab, node_level, count(*) FROM t GROUP BY 2 ORDER BY 2 LIMIT 3;
