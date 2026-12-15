-- TPC-B like transaction of pgbench. The rows that it changes are in the
-- range of this node only, so two nodes never change the same row and
-- logical replication has no conflicts. The SELECT reads any account.
--
-- Variables from the command line:
--   -s <scale>       scale of the database (pgbench sets :scale = 1 for a
--                    custom script without -s)
--   -D node=<k>      number of this node, 1..nnodes
--   -D nnodes=<n>    number of nodes; scale must be >= nnodes
\set naccounts 100000 * :scale
\set ntellers 10 * :scale
\set nbranches :scale
\set aid random(1 + (:node - 1) * :naccounts / :nnodes, :node * :naccounts / :nnodes)
\set tid random(1 + (:node - 1) * :ntellers / :nnodes, :node * :ntellers / :nnodes)
\set bid random(1 + (:node - 1) * :nbranches / :nnodes, :node * :nbranches / :nnodes)
\set raid random(1, :naccounts)
\set delta random(-5000, 5000)
BEGIN;
UPDATE pgbench_accounts SET abalance = abalance + :delta WHERE aid = :aid;
SELECT abalance FROM pgbench_accounts WHERE aid = :raid;
UPDATE pgbench_tellers SET tbalance = tbalance + :delta WHERE tid = :tid;
UPDATE pgbench_branches SET bbalance = bbalance + :delta WHERE bid = :bid;
INSERT INTO pgbench_history (tid, bid, aid, delta, mtime) VALUES (:tid, :bid, :aid, :delta, CURRENT_TIMESTAMP);
END;
