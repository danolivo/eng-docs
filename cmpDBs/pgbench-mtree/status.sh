#!/bin/bash
# Laptop: state of the stand: setup of every VM, the load, the ACE loop.
#   status.sh
PGBM_HOME=$(cd "$(dirname "$0")" && pwd)
. "$PGBM_HOME/env.sh"
for r in $(all_roles); do
    echo "$r setup: $(vm_ssh "$r" 'sudo tail -1 /var/log/pgbm-setup.log 2>/dev/null')"
done
for r in $(node_roles); do
    vm_ssh "$r" 'test -f /opt/pgbm/vm/load.sh && sudo bash /opt/pgbm/vm/load.sh status'
done
vm_ssh ctl 'echo "ctl: pgbm-ace $(systemctl is-active pgbm-ace), pgbm-ace-api $(systemctl is-active pgbm-ace-api)"; sudo tail -4 /var/log/pgbm/ace-run.log 2>/dev/null; sudo tail -4 /var/lib/pgbm/ace/diffs.csv 2>/dev/null'
