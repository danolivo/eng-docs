#!/bin/bash
# Database node: roles, the bench database with pgbench data of scale
# SCALE, the primary key of pgbench_history, the publication. Every node
# gets the same data. Root, from stand.sh. Run reset-node.sh first to make
# the database again.
set -euo pipefail
. /opt/pgbm/vm/common.sh
k=$(self_index)

if lpsql -tAc "SELECT 1 FROM pg_database WHERE datname = '$PGBM_DB'" | grep -q 1; then
    echo "database $PGBM_DB exists on $SELF: run ./reset.sh first"
    exit 1
fi

lpsql <<SQL
DO \$\$BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'bench') THEN
        CREATE ROLE bench LOGIN;
    END IF;
    -- ACE: own role with REPLICATION, member of the owner of the tables
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'ace') THEN
        CREATE ROLE ace LOGIN REPLICATION;
    END IF;
END\$\$;
ALTER ROLE ace PASSWORD '$PGBM_PASSWORD';
GRANT bench TO ace;
CREATE DATABASE $PGBM_DB OWNER bench;
GRANT CREATE ON DATABASE $PGBM_DB TO ace;
SQL

# NO_USER_STATS=1: no VACUUM ANALYZE step in pgbench -i, no ANALYZE after
steps=dtgvp
analyze=on
if [ "${NO_USER_STATS:-0}" = 1 ]; then steps=dtgp; analyze=off; fi
log "$SELF: pgbench -i -s $SCALE -I $steps"
sudo -u postgres "$PGBIN/pgbench" -i -q -I "$steps" -s "$SCALE" -h /var/run/postgresql -U bench "$PGBM_DB"
lpsql -d "$PGBM_DB" -v node="$k" -v nnodes="$PGBM_NODES" -v scale="$SCALE" -v analyze="$analyze" \
    -f "$VMDIR/schema.sql"
log "$SELF: database ready: $(lpsql -d "$PGBM_DB" -tAc 'SELECT count(*) FROM pgbench_accounts') accounts"
