#!/bin/bash
# Laptop: stop the load on every node and the ACE loop, then run the final
# check on the control VM (NO_CHECK=1 skips it): wait for the
# subscriptions, compare every table with the diff of ACE_MODE (mtree
# table-diff, or table-diff with the block lists) and a full table-diff.
# The output ends with FINAL-CHECK-OK or FINAL-CHECK-DIFFERENCES, then
# STOP-OK. The final check of a big database takes long: use BG=1.
#   [BG=1] [NO_CHECK=1] stop.sh
set -euo pipefail
PGBM_HOME=$(cd "$(dirname "$0")" && pwd)
. "$PGBM_HOME/env.sh"
job stop "$@"
vm_ssh_nodes 'sudo bash /opt/pgbm/vm/load.sh stop'
vm_ssh ctl 'sudo systemctl stop pgbm-ace; echo "pgbm-ace: $(systemctl is-active pgbm-ace)"' || true
[ -n "${NO_CHECK:-}" ] && exit 0
vm_ssh ctl 'sudo bash /opt/pgbm/vm/final-check.sh 2>&1 | sudo tee -a /var/log/pgbm/final-check.log'
