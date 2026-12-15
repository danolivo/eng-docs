#!/bin/bash
# Control VM: the state of a run in one short report, from Prometheus and
# diffs.csv. The last line is the verdict:
#   CHECK: OK | STARTING | WARN: <reasons> | FAIL: <reasons>
# FAIL: an exporter is down, ACE stopped or listen is not running, an apply
#       error, a failed diff, or rows of pgbench_accounts, pgbench_history
#       pgbm_pair or pgbm_move that are still different after table-rerun.
# WARN: the load is not running on a node, replication or the ACE slot is
#       far behind, listen was restarted, a node cannot keep the rate,
#       table-diff did not use the block list (ACE_MODE=blockmap).
# Rows of pgbench_branches/pgbench_tellers after rerun are only counted:
# these few rows change many times per second, so the two nodes are seldom
# equal at the moment of a read.
set -uo pipefail
. /opt/pgbm/vm/common.sh
W=/var/lib/pgbm/ace

# pq QUERY: one line per series: "label=value,... value"
pq() {
    curl -s --get http://127.0.0.1:9090/api/v1/query --data-urlencode "query=$1" |
        jq -r '.data.result[]? |
            "\(.metric | to_entries | map(select(.key != "__name__" and .key != "instance" and .key != "job")) | map("\(.key)=\(.value)") | join(",")) \(.value[1])"'
}
# pv QUERY: one number (0 when empty)
pv() {
    local v
    v=$(pq "$1" | awk 'NR == 1 {print $NF}')
    echo "${v:-0}"
}
gt() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a > b) }'; }

fail=""
warn=""

echo "== exporters"
down=$(pq 'up == 0' | cut -d' ' -f1)
if [ -n "$down" ]; then
    echo "down: $down"
    fail="$fail exporter-down"
else
    echo "all up"
fi

echo "== load"
pq 'pgbench_tps' | sed 's/^/tps /'
for n in $(pq 'pgbench_running == 0' | cut -d' ' -f1); do
    [[ $n == node=n* ]] && warn="$warn load-stopped($n)"
done
lag=$(pv 'max(max_over_time(pgbench_schedule_lag_ms[5m]))')
echo "max schedule lag, 5 min: $lag ms"
gt "$lag" 1000 && warn="$warn rate-not-kept"

echo "== replication"
pq 'max_over_time(pgbm_walsender_replay_lag_seconds{application_name=~"pgbm_.*"}[5m])' | sed 's/^/max replay lag 5 min, s: /'
pq 'pgbm_slot_confirmed_lag_bytes{slot_name=~"pgbm_.*"}' | sed 's/^/not confirmed, bytes: /'
rlag=$(pv 'max(pgbm_slot_confirmed_lag_bytes{slot_name=~"pgbm_.*"})')
gt "$rlag" $((64 * 1024 * 1024)) && warn="$warn replication-behind"
aerr=$(pv 'sum(pgbm_sub_apply_errors)')
echo "apply errors: $aerr"
gt "$aerr" 0 && fail="$fail apply-errors"

echo "== ACE"
phase=$(pv 'ace_phase')
up=$(pv 'ace_mtree_listen_up')
restarts=$(pv 'ace_mtree_listen_restarts_total')
echo "mode $ACE_MODE, listen ${LISTEN:-1} ${LISTEN_ARGS:-}; phase $phase (0 wait, 1 init, 2 build, 3 listen + diffs, 4 stopped); listen up $up; listen restarts $restarts; ACE ${PGBM_ACE_COMMIT:-?}"
pq 'pgbm_slot_confirmed_lag_bytes{slot_name!~"pgbm_.*"}' | sed 's/^/ACE slot not confirmed, bytes: /'
alag=$(pv 'max(pgbm_slot_confirmed_lag_bytes{slot_name!~"pgbm_.*"})')
[ "$phase" = 4 ] && fail="$fail ace-stopped"
[ "$phase" = 3 ] && [ "$up" = 0 ] && [ "${LISTEN:-1}" = 1 ] && fail="$fail listen-down"
gt "$restarts" 0 && warn="$warn listen-restarted"
gt "$alag" $((256 * 1024 * 1024)) && warn="$warn ace-slot-behind"

if [ "$ACE_MODE" = blockmap ]; then
    echo "== blockmap: dirty blocks now / all blocks (per node)"
    pq 'ace_blockmap_dirty_blocks' | sed 's/^/dirty: /'
    pq 'max_over_time(ace_blockmap_dirty_blocks[5m])' | sed 's/^/max dirty 5 min: /'
    pq 'ace_blockmap_blocks' | sed 's/^/blocks: /'
fi
echo "== tree or block tables (per node)"
pq 'pgbm_tree_rows' | sed 's/^/rows: /'
pq 'pgbm_tree_analyzed == 0' | cut -d' ' -f1 | sed 's/^/never analyzed: /'
# mtree build makes two Seq Scans of a new tree table (CREATE INDEX); more
# than that in 5 minutes are scans of ACE queries
pq 'increase(pgbm_tree_seq_scan[5m]) > 2.5' | sed 's/^/Seq Scans in 5 min: /'
[ -n "$(pq 'increase(pgbm_tree_seq_scan[5m]) > 2.5')" ] && warn="$warn seqscan-on-tree"
echo "== ACE queries: most shared buffers per call, 5 min (pg_stat_statements)"
pq 'topk(5, sum by (query) (rate(pgbm_ace_stmt_blks[5m])) / sum by (query) (rate(pgbm_ace_stmt_calls[5m]) > 0))' | sed 's/^/  /'

echo "== diffs (whole run, from diffs.csv)"
if [ -f "$W/diffs.csv" ]; then
    # blocks: most blocks that differed in one diff; full: diffs that compared
    # the whole table (blockmap only)
    printf "%-18s %6s %6s %6s %10s %12s %10s %7s %5s\n" table runs errors "rc=3" "with rows" "after rerun" "last (s)" blocks full
    awk -F, 'NR > 1 {
            runs[$2]++
            # exit 3: complete only up to the changes marked by listen
            if ($3 == 3) inc[$2]++
            else if ($3 != 0 && $8 == "") err[$2]++
            if ($5 > 0) found[$2]++
            if ($6 > 0) conf[$2]++
            last[$2] = $4
            if ($9 + 0 > blocks[$2]) blocks[$2] = $9 + 0
            if ($10 == 1) full[$2]++
        }
        END {
            for (t in runs)
                printf "%-18s %6d %6d %6d %10d %12d %10s %7d %5d\n", t, runs[t], err[t], inc[t], found[t], conf[t], last[t], blocks[t], full[t]
        }' "$W/diffs.csv" | sort | tee /tmp/pgbm-check.$$
    while read -r t runs err inc found conf last blocks full; do
        gt "$err" 0 && fail="$fail diff-errors($t)"
        gt "$full" 0 && warn="$warn full-scans($t)"
        case $t in
        pgbench_accounts | pgbench_history | pgbm_pair | pgbm_move) gt "$conf" 0 && fail="$fail rows-after-rerun($t)" ;;
        esac
    done < /tmp/pgbm-check.$$
    rm -f /tmp/pgbm-check.$$
    echo "last lines:"
    tail -n 4 "$W/diffs.csv"
else
    echo "no diffs yet"
fi

if [ -n "$fail" ]; then
    echo "CHECK: FAIL:$fail${warn:+; warn:$warn}"
elif [ "$phase" -lt 3 ] 2> /dev/null; then
    echo "CHECK: STARTING"
elif [ -n "$warn" ]; then
    echo "CHECK: WARN:$warn"
else
    echo "CHECK: OK"
fi
