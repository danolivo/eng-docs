#!/bin/bash
# Control VM: after provision.sh copied new scripts to a VM whose setup is
# done, install the dashboard and the Prometheus targets again.
set -uo pipefail
. /opt/pgbm/vm/common.sh
if [ "$(tail -1 /var/log/pgbm-setup.log 2> /dev/null)" != SETUP-OK ]; then
    echo "ctl: setup is not done; nothing to refresh"
    exit 0
fi
install -o grafana -m 644 "$VMDIR/grafana/pgbm.json" /var/lib/grafana/dashboards/pgbm.json
bash "$VMDIR/prom-config.sh"
bash "$VMDIR/api-setup.sh"
echo "ctl: dashboard, Prometheus targets and ACE API refreshed"
