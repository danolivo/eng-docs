#!/bin/bash
# Laptop: address and password of Grafana. Without a local copy of the
# password, it is read from ctl.
PGBM_HOME=$(cd "$(dirname "$0")" && pwd)
. "$PGBM_HOME/env.sh"
pw=$(cat "$SECRETS/grafana-password" 2> /dev/null)
[ -n "$pw" ] || pw=$(vm_ssh ctl 'sudo sed -n "s/^PGBM_GRAFANA_PASSWORD=//p" /etc/pgbm/stand.env')
echo "http://$(cloud_external_ip ctl):3000"
echo "user: admin"
echo "password: $pw"
