#!/bin/bash
# Laptop: wait until the subscription slots on every node have confirmed
# all WAL (less than 1 MB behind); at most $1 seconds (default 1200).
cd "$(dirname "$0")/.." || exit 1
PGBM_HOME=$PWD
. ./env.sh
end=$((SECONDS + ${1:-1200}))
while [ $SECONDS -lt $end ]; do
    behind=0
    for r in $(node_roles); do
        b=$(vm_ssh "$r" "sudo -u postgres psql -X -tA -d bench -c \"SELECT coalesce(max(pg_wal_lsn_diff(pg_current_wal_lsn(), confirmed_flush_lsn)), 0)::bigint FROM pg_replication_slots WHERE slot_name LIKE 'pgbm\\_%'\"" < /dev/null)
        [ "${b:-1}" -gt 1048576 ] && behind=1
        echo "$(date +%T) $r $b"
    done
    [ $behind = 0 ] && exit 0
    sleep 15
done
exit 1
