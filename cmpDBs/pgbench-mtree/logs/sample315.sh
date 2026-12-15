#!/bin/bash
# One sample per node: ACE slot lag, walsender state, commits per second
# of the node, dead/live rows of the tree tables.
cd "$(dirname "$0")/.."
for n in n1 n2; do
  ./vm.sh $n "sudo -u postgres psql -X -qAt -d bench -c \"
select '$n', to_char(now(),'HH24:MI:SS'),
  pg_size_pretty(pg_current_wal_lsn() - s.confirmed_flush_lsn) as ace_lag,
  pg_current_wal_lsn() - s.confirmed_flush_lsn as ace_lag_bytes,
  coalesce(w.state,'-') as ws_state,
  (select sum(n_dead_tup) from pg_stat_user_tables where schemaname='pgedge_ace' and relname like 'ace_mtree_%') as tree_dead,
  (select sum(n_live_tup) from pg_stat_user_tables where schemaname='pgedge_ace' and relname like 'ace_mtree_%') as tree_live,
  (select sum(n_tup_upd) from pg_stat_user_tables where schemaname='pgedge_ace' and relname like 'ace_mtree_%') as tree_upd,
  (select xact_commit from pg_stat_database where datname='bench') as commits
from pg_replication_slots s left join pg_stat_replication w on w.pid = s.active_pid
where s.slot_name like 'ace%'\"" 2>/dev/null
done
