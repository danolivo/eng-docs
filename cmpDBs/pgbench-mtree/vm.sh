#!/bin/bash
# Laptop: run a command on one VM of the stand.
#   vm.sh n1|n2|...|ctl 'command'
PGBM_HOME=$(cd "$(dirname "$0")" && pwd)
. "$PGBM_HOME/env.sh"
role=$1
shift
vm_ssh "$role" "$*"
