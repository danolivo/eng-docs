#!/bin/bash
# Laptop: make the test database on every node (pgbench -i -s SCALE, the
# primary key of pgbench_history, the publication) and the subscriptions
# between all nodes. After provision.sh and SETUP-OK on every VM. To make
# it again: ./reset.sh, then ./stand.sh.
#   [BG=1] [SCALE=10] stand.sh
set -euo pipefail
PGBM_HOME=$(cd "$(dirname "$0")" && pwd)
. "$PGBM_HOME/env.sh"
job stand "$@"
[ "$SCALE" -ge "$NODES" ] || die "SCALE ($SCALE) must be >= NODES ($NODES)"
for r in $(all_roles); do
    s=$(vm_ssh "$r" 'sudo tail -1 /var/log/pgbm-setup.log 2>/dev/null')
    [ "$s" = SETUP-OK ] || die "$r: setup is not ready ($s)"
done
push_run_env
log "init the database on every node, scale $SCALE"
vm_ssh_nodes 'sudo bash /opt/pgbm/vm/init-node.sh'
log "subscriptions"
# One node at a time: CREATE SUBSCRIPTION has an xid while it creates the
# slot on the other node, and the slot waits for the running transactions
# there. Two nodes that subscribe to each other at the same time wait for
# each other forever.
for r in $(node_roles); do
    vm_ssh "$r" 'sudo bash /opt/pgbm/vm/subscribe.sh' 2>&1 | sed "s/^/[$r] /"
done
log "stand ready; start the run with ./run.sh"
