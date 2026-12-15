#!/bin/bash
# Database node: PostgreSQL from PGDG, node_exporter, postgres_exporter,
# the pgbench progress exporter. Runs once, as root, from provision.sh.
# The last line of /var/log/pgbm-setup.log is SETUP-OK or SETUP-FAILED.
exec >> /var/log/pgbm-setup.log 2>&1
set -euxo pipefail
trap 'echo SETUP-FAILED' ERR
. /opt/pgbm/vm/common.sh
export DEBIAN_FRONTEND=noninteractive

chmod 600 /var/log/pgbm-setup.log
apt-get update
apt-get install -y curl ca-certificates gnupg jq postgresql-common
/usr/share/postgresql-common/pgdg/apt.postgresql.org.sh -y
# no default cluster: it is made below with our settings
sed -i 's/^#*\s*create_main_cluster.*/create_main_cluster = false/' /etc/postgresql-common/createcluster.conf
apt-get install -y -o Dpkg::Options::=--force-confold \
    "postgresql-$PG_MAJOR" prometheus-node-exporter prometheus-postgres-exporter

pg_dropcluster --stop "$PG_MAJOR" main 2>/dev/null || true
pg_createcluster "$PG_MAJOR" main
conf=/etc/postgresql/$PG_MAJOR/main
mem_mb=$(awk '/MemTotal/ {print int($2 / 1024)}' /proc/meminfo)
cat > "$conf/conf.d/pgbm.conf" <<CONF
listen_addresses = 'localhost,$MY_IP'
max_connections = 200
shared_buffers = $((mem_mb / 4))MB
effective_cache_size = $((mem_mb * 3 / 4))MB
wal_level = logical
max_wal_senders = 16
max_replication_slots = 16
max_logical_replication_workers = 8
track_commit_timestamp = on
track_io_timing = on
max_wal_size = 8GB
max_slot_wal_keep_size = $PGBM_SLOT_WAL_KEEP
checkpoint_timeout = 15min
log_line_prefix = '%m [%p] %q%u@%d/%a '
log_autovacuum_min_duration = 10s
# plans of ACE: auto_explain is on only for the role ace, from plans.sh
# (ALTER ROLE ace SET auto_explain.log_min_duration); pgbench is not logged
shared_preload_libraries = 'pg_stat_statements,auto_explain'
compute_query_id = on
pg_stat_statements.max = 10000
pg_stat_statements.track_planning = on
logging_collector = on
log_destination = 'stderr,jsonlog'
log_rotation_age = 1d
log_rotation_size = 1GB
auto_explain.log_min_duration = -1
auto_explain.log_analyze = on
auto_explain.log_timing = off
auto_explain.log_buffers = on
auto_explain.log_format = json
auto_explain.log_settings = on
auto_explain.log_nested_statements = on
CONF
# bench: local trust for pgbench; nodes and ctl: password from the subnet
sed -i '0,/^local/s//local   all             bench                                   trust\nlocal/' "$conf/pg_hba.conf"
echo "host    $PGBM_DB  all  $PGBM_CIDR  scram-sha-256" >> "$conf/pg_hba.conf"
systemctl enable --now "postgresql@$PG_MAJOR-main"

# roles that do not depend on the database
lpsql <<SQL
ALTER ROLE postgres PASSWORD '$PGBM_PASSWORD';
CREATE ROLE prometheus LOGIN IN ROLE pg_monitor;
SQL

# exporters listen on the internal address only
mkdir -p "$TEXTFILE_DIR" "$LOGDIR"
chown postgres:postgres "$LOGDIR"
cat > /etc/default/prometheus-node-exporter <<EOF
ARGS="--web.listen-address=$MY_IP:9100 --collector.textfile.directory=$TEXTFILE_DIR"
EOF
cat > /etc/default/prometheus-postgres-exporter <<EOF
DATA_SOURCE_NAME="host=/var/run/postgresql dbname=$PGBM_DB user=prometheus sslmode=disable"
ARGS="--web.listen-address=$MY_IP:9187 --disable-default-metrics --disable-settings-metrics --no-collector.bgwriter --extend.query-path=$VMDIR/pg-queries.yaml"
EOF
# --no-collector.bgwriter: the bgwriter collector of postgres_exporter
# 0.11 reads columns that PostgreSQL 17 moved to pg_stat_checkpointer, so it
# logs an error on every scrape; the dashboard does not use it.
systemctl restart prometheus-node-exporter prometheus-postgres-exporter

# pgbench progress -> textfile metrics
cat > /etc/systemd/system/pgbm-pgbench-exporter.service <<EOF
[Unit]
Description=pgbench progress to node_exporter textfile
[Service]
ExecStart=/bin/bash $VMDIR/pgbench-exporter.sh
Restart=always
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now pgbm-pgbench-exporter

echo SETUP-OK
