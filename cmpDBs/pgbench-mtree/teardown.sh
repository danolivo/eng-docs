#!/bin/bash
# Laptop: CLOUD=gce: delete every VM of the stand (label purpose=STAND) and
# its firewall rule, then show what is left. CLOUD=hosts: nothing (the VMs
# are yours; ./reset.sh drops the test database).
#   [BG=1] teardown.sh
set -uo pipefail
PGBM_HOME=$(cd "$(dirname "$0")" && pwd)
. "$PGBM_HOME/env.sh"
job teardown "$@"
cloud_delete_all
