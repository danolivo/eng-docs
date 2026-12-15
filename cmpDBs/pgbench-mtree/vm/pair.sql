-- Changes of pgbm_pair (two-column key) in the k1 range of this node: 70%
-- upserts, 30% deletes. Variables as in bench.sql (-s, -D node, -D nnodes).
\set nk1 100 * :scale
\set k1 random(1 + (:node - 1) * :nk1 / :nnodes, :node * :nk1 / :nnodes)
\set k2 random(1, 100)
\set op random(1, 10)
\if :op <= 3
DELETE FROM pgbm_pair WHERE k1 = :k1 AND k2 = :k2;
\else
INSERT INTO pgbm_pair (k1, k2, v) VALUES (:k1, :k2, 1)
    ON CONFLICT (k1, k2) DO UPDATE SET v = pgbm_pair.v + 1;
\endif
