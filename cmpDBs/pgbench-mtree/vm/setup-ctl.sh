#!/bin/bash
# Control VM: psql, node_exporter, Prometheus, Grafana with the dashboard
# of the stand, the unit of the ACE loop. Runs once, as root, from
# provision.sh. The last line of /var/log/pgbm-setup.log is SETUP-OK or
# SETUP-FAILED.
exec >> /var/log/pgbm-setup.log 2>&1
set -euxo pipefail
trap 'echo SETUP-FAILED' ERR
chmod 600 /var/log/pgbm-setup.log
. /opt/pgbm/vm/common.sh
export DEBIAN_FRONTEND=noninteractive

apt-get update
apt-get install -y curl ca-certificates gnupg jq postgresql-common apt-transport-https
/usr/share/postgresql-common/pgdg/apt.postgresql.org.sh -y
mkdir -p /etc/apt/keyrings
curl -fsSL https://apt.grafana.com/gpg.key | gpg --dearmor --yes -o /etc/apt/keyrings/grafana.gpg
echo "deb [signed-by=/etc/apt/keyrings/grafana.gpg] https://apt.grafana.com stable main" \
    > /etc/apt/sources.list.d/grafana.list
apt-get update
apt-get install -y "postgresql-client-$PG_MAJOR" prometheus prometheus-node-exporter grafana

mkdir -p "$TEXTFILE_DIR" "$LOGDIR" /var/lib/pgbm/ace
cat > /etc/default/prometheus-node-exporter <<EOF
ARGS="--web.listen-address=$MY_IP:9100 --collector.textfile.directory=$TEXTFILE_DIR"
EOF
systemctl restart prometheus-node-exporter

# Prometheus: local only, 5 s scrape
cat > /etc/default/prometheus <<EOF
ARGS="--web.listen-address=127.0.0.1:9090 --storage.tsdb.retention.time=30d"
EOF
bash "$VMDIR/prom-config.sh"

# Grafana: password login only, the dashboard of the stand is the home page
cat >> /etc/default/grafana-server <<EOF
GF_SECURITY_ADMIN_USER=admin
GF_SECURITY_ADMIN_PASSWORD=$PGBM_GRAFANA_PASSWORD
GF_AUTH_ANONYMOUS_ENABLED=false
GF_USERS_ALLOW_SIGN_UP=false
GF_ANALYTICS_REPORTING_ENABLED=false
GF_SERVER_HTTP_PORT=3000
GF_DASHBOARDS_DEFAULT_HOME_DASHBOARD_PATH=/var/lib/grafana/dashboards/pgbm.json
EOF
mkdir -p /var/lib/grafana/dashboards
install -m 644 "$VMDIR/grafana/datasource.yaml" /etc/grafana/provisioning/datasources/pgbm.yaml
install -m 644 "$VMDIR/grafana/dashboards.yaml" /etc/grafana/provisioning/dashboards/pgbm.yaml
install -m 644 "$VMDIR/grafana/pgbm.json" /var/lib/grafana/dashboards/pgbm.json
chown -R grafana:grafana /var/lib/grafana/dashboards
systemctl enable grafana-server
systemctl restart grafana-server

# the ACE loop: started by run.sh, stopped by stop.sh
cat > /etc/systemd/system/pgbm-ace.service <<EOF
[Unit]
Description=ACE: mtree init, build, listen and a table-diff every DIFF_INTERVAL
[Service]
ExecStart=/bin/bash $VMDIR/ace-run.sh
WorkingDirectory=/var/lib/pgbm/ace
StandardOutput=append:$LOGDIR/ace-run.log
StandardError=append:$LOGDIR/ace-run.log
TimeoutStopSec=60
EOF
systemctl daemon-reload

/usr/local/bin/ace --version || true
# the ACE HTTP API with mutual TLS
bash "$VMDIR/api-setup.sh"
echo SETUP-OK
