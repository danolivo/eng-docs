#!/bin/bash
# Control VM: summary of one time window of a run, from Prometheus and the
# CSV files of the ACE loop. For the report of a series of runs.
#   window.sh LABEL START_EPOCH END_EPOCH
set -uo pipefail
. /opt/pgbm/vm/common.sh
W=/var/lib/pgbm/ace
label=$1 a=$2 b=$3
d=$((b - a))
# pv EXPR: one number per series, evaluated at the end of the window
pq() {
    curl -s --get http://127.0.0.1:9090/api/v1/query --data-urlencode "query=$1" --data-urlencode "time=$b" |
        jq -r '.data.result[]? | "\(.metric | to_entries | map(select(.key != "__name__" and .key != "instance" and .key != "job")) | map("\(.value)") | join("/")) \(.value[1] | tonumber | . * 100 | round / 100)"' | tr '\n' ' '
}
echo "### $label ($(date -d @"$a" '+%T')-$(date -d @"$b" '+%T'), ${d} s)"
echo "tps avg: $(pq "avg_over_time(pgbench_tps[${d}s])")"
echo "schedule lag max ms: $(pq "max_over_time(pgbench_schedule_lag_ms[${d}s])")"
echo "commits/s on server: $(pq "rate(pgbm_db_xact_commit[${d}s])")"
echo "cpu % avg: $(pq "100 * (1 - avg by (node) (rate(node_cpu_seconds_total{mode=\"idle\"}[${d}s])))")"
echo "replay lag max s: $(pq "max_over_time(pgbm_walsender_replay_lag_seconds{application_name=~\"pgbm_.*\"}[${d}s])")"
echo "sub slot lag max MB: $(pq "max_over_time(pgbm_slot_confirmed_lag_bytes{slot_name=~\"pgbm_.*\"}[${d}s]) / 1048576")"
echo "sub slot lag end MB: $(pq "pgbm_slot_confirmed_lag_bytes{slot_name=~\"pgbm_.*\"} / 1048576")"
echo "ACE slot lag max MB: $(pq "max_over_time(pgbm_slot_confirmed_lag_bytes{slot_name!~\"pgbm_.*\"}[${d}s]) / 1048576")"
echo "ACE slot lag end MB: $(pq "pgbm_slot_confirmed_lag_bytes{slot_name!~\"pgbm_.*\"} / 1048576")"
echo "WAL MB/s: $(pq "rate(pgbm_wal_lsn_bytes[${d}s]) / 1048576" 2>/dev/null)"
echo "listen restarts (total): $(pq 'ace_mtree_listen_restarts_total')"
if ls $W/blocks*.csv > /dev/null 2>&1; then
    echo "dirty blocks (max / avg over samples, per node/table):"
    awk -F, -v a="$(date -d @"$a" '+%F %T')" -v b="$(date -d @"$b" '+%F %T')" 'FNR > 1 && $1 >= a && $1 <= b {
            k = $2 "/" $3; n[k]++; s[k] += $4; if ($4 > m[k]) m[k] = $4; tot[k] = $5 }
        END { for (k in n) printf "  %-26s max %6d avg %8.1f of %d\n", k, m[k], s[k] / n[k], tot[k] }' $W/blocks*.csv | sort
fi
echo "diffs:"
awk -F, -v a="$(date -d @"$a" '+%F %T')" -v b="$(date -d @"$b" '+%F %T')" 'FNR > 1 && $1 >= a && $1 <= b {
        n[$2]++; s[$2] += $4; if ($4 > m[$2]) m[$2] = $4; rc[$2 "," $3]++
        if ($5 > 0) r[$2]++; if ($6 > 0) c[$2]++; if ($10 == 1) f[$2]++; if ($9 + 0 > bl[$2]) bl[$2] = $9 + 0 }
    END { for (t in n) {
            codes = ""; for (k in rc) { split(k, p, ","); if (p[1] == t) codes = codes " rc" p[2] "=" rc[k] }
            printf "  %-18s n %3d avg %6.2f s max %6.2f s; rows %d, after rerun %d, full %d, max blocks %d;%s\n", t, n[t], s[t] / n[t], m[t], r[t], c[t], f[t], bl[t], codes } }' $W/diffs*.csv | sort
