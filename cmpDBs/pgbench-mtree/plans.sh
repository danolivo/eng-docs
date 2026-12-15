#!/bin/bash
# Laptop: plans of the ACE statements (auto_explain for the role ace only;
# pgbench is not logged).
#   plans.sh on [MS]          log plans of ACE statements of MS ms or more
#                             (default 0) on every node; mtree listen starts
#                             again at once so that its sessions log too
#   plans.sh off              stop it (listen starts again too)
#   plans.sh reset            pg_stat_statements_reset() and new log files
#   plans.sh report [ARGS]    report of every node: queries by rows read,
#                             flags SEQ, FILTER, JOINF, NOCOND, LEAFLVL
#                             (ARGS: --since MINUTES --top N --min-rows N)
# With MS = 0 and a large tree, mtree build logs one plan per leaf: turn
# plans on after the build, or use MS of about 10.
set -euo pipefail
PGBM_HOME=$(cd "$(dirname "$0")" && pwd)
. "$PGBM_HOME/env.sh"
cmd=${1:-report}
shift || true
case $cmd in
on | off)
    vm_ssh_nodes "sudo bash /opt/pgbm/vm/plans-node.sh $cmd $*"
    vm_ssh ctl 'systemctl is-active -q pgbm-ace && sudo systemctl kill -s USR1 --kill-who=main pgbm-ace && echo "ctl: mtree listen starts again"' || true
    ;;
reset)
    vm_ssh_nodes 'sudo bash /opt/pgbm/vm/plans-node.sh reset'
    ;;
report)
    for r in $(node_roles); do
        echo "===== $r"
        vm_ssh "$r" "sudo bash /opt/pgbm/vm/plans-node.sh report $*"
    done
    ;;
*)
    sed -n '2,13p' "$0"
    exit 1
    ;;
esac
