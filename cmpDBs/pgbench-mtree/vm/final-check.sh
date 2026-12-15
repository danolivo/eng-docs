#!/bin/bash
# Control VM: the check at the end of a run, when the load and the ACE loop
# are stopped. Waits until every subscription has confirmed the WAL of its
# publisher, then compares each table twice: first with the stored hashes
# of ACE_MODE (mtree table-diff, or table-diff with the block lists), each
# with its own CDC drain because listen is not running; then the full
# table-diff (for blockmap: with an ace.yaml that has no block list). On a
# stand without conflicts both must find 0 rows. Root, from stop.sh.
#
# PGBM_LOCAL=1: as in ace-run.sh.
set -uo pipefail
export LC_ALL=C
if [ -z "${PGBM_LOCAL:-}" ]; then
    . /opt/pgbm/vm/common.sh
else
    . "$(dirname "$0")/ace-mode.sh"
fi
ACE=${ACE:-/usr/local/bin/ace}
W=${ACE_WORK:-/var/lib/pgbm/ace}
CL=$PGBM_STAND
TABLES=${TABLES:-"pgbench_accounts pgbench_branches pgbench_tellers pgbench_history pgbm_pair pgbm_move"}
WAIT_SECONDS=${WAIT_SECONDS:-600}
export ACE_PGSERVICEFILE=$W/pg_service.conf PGSERVICEFILE=$W/pg_service.conf ACE_CONFIG=$W/ace.yaml
log() { echo "== $(date '+%F %T') $*"; }
q() { psql -X -tA "service=$CL.$1" -c "$2"; }

# 1. the subscriptions catch up with the end of the load
declare -A target
for k in $(seq 1 "$PGBM_NODES"); do
    target[$k]=$(q "n$k" "SELECT pg_current_wal_lsn()")
done
log "waiting for the subscriptions (at most $WAIT_SECONDS s)"
deadline=$((SECONDS + WAIT_SECONDS))
while true; do
    behind=0
    for k in $(seq 1 "$PGBM_NODES"); do
        n=$(q "n$k" "SELECT count(*) FROM pg_replication_slots
                     WHERE slot_name LIKE 'pgbm\_%' AND database = current_database()
                       AND (confirmed_flush_lsn IS NULL OR confirmed_flush_lsn < '${target[$k]}')")
        behind=$((behind + n))
    done
    [ "$behind" -eq 0 ] && break
    if [ $SECONDS -ge $deadline ]; then
        log "subscriptions are still behind after $WAIT_SECONDS s; the check goes on"
        break
    fi
    sleep 2
done
log "subscriptions confirmed: ${target[*]}"

# 2. compare
dir=$W/final-$(date +%Y%m%d-%H%M%S)
mkdir -p "$dir"
cd "$dir" || exit 1
rows_of() {
    local res
    res=$(ls -1d public_"$1"_diffs-*/ 2>/dev/null | tail -1)
    [ -z "$res" ] && { echo 0; return; }
    jq '[.pairs[]? | (.node1_only // 0) + (.node2_only // 0) + (.changed // 0)] | add // 0' "${res%/}/manifest.json"
}
write_full_config "$W/ace.yaml" "$W/ace-full.yaml"
if [ "$ACE_MODE" = blockmap ]; then
    # The slot keeps the changes after the stop of listen. Without update,
    # table-diff finds too many dirty blocks in a hot table and compares the
    # whole table, so the block list would not be checked.
    t0=$SECONDS
    "$ACE" blockmap update "$CL" > blockmap-update.log 2>&1
    log "blockmap update: exit $?, $((SECONDS - t0)) s"
fi
if [ "$ACE_MODE" = blockmap ]; then
    printf "%-18s %16s %8s %16s\n" table "blockmap diff" blocks "full table-diff" | tee summary.txt
else
    printf "%-18s %16s %16s\n" table "mtree table-diff" "table-diff" | tee summary.txt
fi
bad=0
for t in $TABLES; do
    mkdir -p "stored-$t" "full-$t"
    blocks=""
    if [ "$ACE_MODE" = blockmap ]; then
        (cd "stored-$t" && "$ACE" table-diff "$CL" "public.$t" > diff.log 2>&1)
        rc1=$?
        blocks=$(sed -n 's/.*blockmap: \([0-9][0-9]*\) blocks of .* differ.*/\1/p' "stored-$t/diff.log" | tail -1)
        grep -q "comparing the whole table" "stored-$t/diff.log" && blocks="full"
    else
        (cd "stored-$t" && "$ACE" mtree table-diff "$CL" "public.$t" > diff.log 2>&1)
        rc1=$?
    fi
    m=$(cd "stored-$t" && rows_of "$t")
    (cd "full-$t" && ACE_CONFIG=$W/ace-full.yaml "$ACE" table-diff "$CL" "public.$t" > diff.log 2>&1)
    rc2=$?
    f=$(cd "full-$t" && rows_of "$t")
    if [ "$ACE_MODE" = blockmap ]; then
        printf "%-18s %10s %5s %8s %10s %5s\n" "$t" "$m" "(rc=$rc1)" "${blocks:-?}" "$f" "(rc=$rc2)" | tee -a summary.txt
    else
        printf "%-18s %10s %5s %10s %5s\n" "$t" "$m" "(rc=$rc1)" "$f" "(rc=$rc2)" | tee -a summary.txt
    fi
    [ "$m" != 0 ] || [ "$f" != 0 ] && bad=1
    # the data is equal, the stored hashes are not: they lost changes
    [ "$m" != 0 ] && [ "$f" = 0 ] && echo "TREE-STALE $t: the $ACE_MODE diff finds $m rows, table-diff finds none" | tee -a summary.txt
    if [ "$ACE_MODE" = blockmap ]; then
        # blocks differ but their rows are equal: block hashes lost changes
        [ -n "$blocks" ] && [ "$blocks" != full ] && [ "$blocks" != 0 ] && [ "$f" = 0 ] &&
            { echo "BLOCKMAP-STALE $t: $blocks blocks differ, the data is equal" | tee -a summary.txt; bad=1; }
        [ "$blocks" = full ] && { echo "BLOCKMAP-NOT-USED $t: table-diff compared the whole table, see stored-$t/diff.log" | tee -a summary.txt; bad=1; }
    fi
    # the full diff finds rows that the stored hashes miss
    [ "$m" != "$f" ] && echo "MISMATCH $t: the $ACE_MODE diff finds $m rows, table-diff finds $f" | tee -a summary.txt
    [ "$rc1" != 0 ] || [ "$rc2" != 0 ] && bad=1
done
log "results in $dir"
[ $bad -eq 0 ] && echo "FINAL-CHECK-OK" || echo "FINAL-CHECK-DIFFERENCES"
