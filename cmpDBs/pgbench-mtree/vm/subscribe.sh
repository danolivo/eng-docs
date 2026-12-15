#!/bin/bash
# Database node: subscribe to the publication of every other node. The
# data is the same on all nodes, so no copy. origin = none: a change that
# came from another node is not sent on, so there are no loops. Root, from
# stand.sh after init-node.sh on all nodes.
set -euo pipefail
. /opt/pgbm/vm/common.sh
k=$(self_index)

for j in $(seq 1 "$PGBM_NODES"); do
    [ "$j" -eq "$k" ] && continue
    sub=pgbm_n${k}_from_n${j}
    lpsql -d "$PGBM_DB" -c "CREATE SUBSCRIPTION $sub
        CONNECTION 'host=$(node_ip "$j") port=5432 dbname=$PGBM_DB user=postgres password=$PGBM_PASSWORD'
        PUBLICATION pgbm_pub
        WITH (copy_data = false, origin = none)"
    log "$SELF: subscription $sub created"
done
