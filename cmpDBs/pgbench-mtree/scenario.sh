#!/bin/bash
# Laptop: one step of a test scenario on the control VM while the run goes
# on. See vm/scenario.sh for the list; examples:
#   scenario.sh analyze-trees
#   scenario.sh update pgbm_pair --rebalance
#   scenario.sh kill-listen
#   scenario.sh pause-listen 10
#   scenario.sh burst 200000
#   BG=1 scenario.sh rebuild pgbench_accounts; ./wait.sh scenario
set -euo pipefail
PGBM_HOME=$(cd "$(dirname "$0")" && pwd)
. "$PGBM_HOME/env.sh"
job scenario "$@"
vm_ssh ctl "sudo bash /opt/pgbm/vm/scenario.sh $*"
