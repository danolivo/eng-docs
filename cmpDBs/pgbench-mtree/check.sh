#!/bin/bash
# Laptop: one short report of a run (load, replication, ACE, diffs) with a
# verdict in the last line: CHECK: OK | STARTING | WARN: ... | FAIL: ...
# See vm/check.sh for the rules.
PGBM_HOME=$(cd "$(dirname "$0")" && pwd)
. "$PGBM_HOME/env.sh"
vm_ssh ctl 'sudo bash /opt/pgbm/vm/check.sh'
