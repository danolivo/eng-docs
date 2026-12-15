#!/bin/bash
# Laptop: stop everything and drop the test database on every node
# (subscriptions and replication slots first, the slot of ACE too).
# Then ./stand.sh makes it again.
#   [BG=1] reset.sh
set -euo pipefail
PGBM_HOME=$(cd "$(dirname "$0")" && pwd)
. "$PGBM_HOME/env.sh"
job reset "$@"
vm_ssh ctl 'sudo systemctl stop pgbm-ace'
vm_ssh_nodes 'sudo bash /opt/pgbm/vm/reset-node.sh'
