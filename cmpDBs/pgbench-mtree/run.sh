#!/bin/bash
# Laptop: start a run. The pgbench load starts on every node; ACE on the
# control VM waits ACE_START_DELAY seconds, builds the trees (ACE_MODE=mtree)
# or block lists (ACE_MODE=blockmap), starts listen and runs a diff every
# DIFF_INTERVAL seconds. Check it a few minutes later with ./check.sh.
#   [BG=1] [ACE_MODE=blockmap RATE=300 CLIENTS=4 DURATION=86400 ...] run.sh
set -euo pipefail
PGBM_HOME=$(cd "$(dirname "$0")" && pwd)
. "$PGBM_HOME/env.sh"
job run "$@"
push_run_env
vm_ssh_nodes 'sudo bash /opt/pgbm/vm/load.sh start'
vm_ssh ctl 'sudo systemctl restart pgbm-ace'
log "ACE loop started on ctl (/var/log/pgbm/ace-run.log)"
echo "Grafana: http://$(cloud_external_ip ctl):3000  user admin, password: ./grafana.sh"
