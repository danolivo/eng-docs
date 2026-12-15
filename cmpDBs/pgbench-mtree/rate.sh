#!/bin/bash
# Laptop: change the pgbench rate on every node while the run goes on. The
# ACE loop keeps running (no new build): only the load starts again with
# the new RATE (and CLIENTS) from the environment.
#   RATE=600 [CLIENTS=8] rate.sh
set -euo pipefail
PGBM_HOME=$(cd "$(dirname "$0")" && pwd)
. "$PGBM_HOME/env.sh"
job rate "$@"
push_run_env
vm_ssh_nodes 'sudo bash /opt/pgbm/vm/load.sh stop; sudo bash /opt/pgbm/vm/load.sh start'
log "load restarted: rate $RATE per node, $CLIENTS clients"
