#!/bin/bash
# Database node: stop the load, drop the subscriptions, the replication
# slots of the bench database (also the one of ACE) and the database.
# Root, from reset.sh.
set -uo pipefail
. /opt/pgbm/vm/common.sh

systemctl stop pgbm-load 2>/dev/null
systemctl reset-failed pgbm-load 2>/dev/null
if ! lpsql -tAc "SELECT 1 FROM pg_database WHERE datname = '$PGBM_DB'" | grep -q 1; then
    log "$SELF: no database $PGBM_DB"
    exit 0
fi
for sub in $(lpsql -d "$PGBM_DB" -tAc "SELECT subname FROM pg_subscription"); do
    # do not drop the slot on the other node: it does that itself
    lpsql -d "$PGBM_DB" -c "ALTER SUBSCRIPTION $sub DISABLE" \
        -c "ALTER SUBSCRIPTION $sub SET (slot_name = NONE)" \
        -c "DROP SUBSCRIPTION $sub"
done
for i in $(seq 1 30); do
    lpsql -tAc "SELECT pg_terminate_backend(pid) FROM pg_stat_activity
                WHERE datname = '$PGBM_DB' AND pid <> pg_backend_pid()" > /dev/null
    lpsql -tAc "SELECT pg_drop_replication_slot(slot_name) FROM pg_replication_slots
                WHERE database = '$PGBM_DB' AND NOT active" > /dev/null
    left=$(lpsql -tAc "SELECT count(*) FROM pg_replication_slots WHERE database = '$PGBM_DB'")
    [ "$left" -eq 0 ] && break
    sleep 1
done
lpsql -c "DROP DATABASE $PGBM_DB WITH (FORCE)"
log "$SELF: database $PGBM_DB dropped"
