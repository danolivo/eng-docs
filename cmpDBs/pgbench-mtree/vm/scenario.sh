#!/bin/bash
# Control VM: one step of a test scenario while the run goes on. Root, from
# scenario.sh on the laptop. The output ends with SCENARIO-OK or
# SCENARIO-FAILED and goes to /var/log/pgbm/scenario.log too.
#
# G below is the command group of ACE_MODE: mtree or blockmap.
#
#   analyze-trees              ANALYZE every tree or block table on every node
#   autoanalyze-trees on|off   ANALYZE of the tree tables by autovacuum
#                              (vacuum goes on in both cases)
#   update TABLE [ARGS]        ace mtree update, e.g. 'update pgbm_pair --rebalance';
#                              blockmap: ace blockmap update (all tables; next
#                              to listen it only hashes the dirty blocks)
#   diff TABLE                 now: the diff with the stored hashes (mtree
#                              table-diff, or table-diff with the block list)
#                              and the full table-diff
#   rebuild TABLE              mtree teardown-table + mtree build, listen goes
#                              on. blockmap: blockmap build while listen runs;
#                              when build waits for the slot, listen pauses for
#                              PAUSE minutes (default 1), so build can store
#                              the list; listen then starts again
#   diff-storm SECONDS PAR [TABLES]  PAR loops of table-diff at the same time,
#                              back to back, for SECONDS, next to the ACE loop;
#                              results in scenario/<time>-diff-storm/storm.csv
#   kill-listen [SIGNAL]       kill G listen (default KILL); the loop starts
#                              it again at the next round (counted)
#   pause-listen MINUTES       stop G listen for MINUTES; the diffs then
#                              drain the slot themselves
#   burst ROWS                 on every node, one transaction that updates
#                              ROWS accounts of the range of the node
#   holes                      on every node, delete 90% of the k1 values of
#                              pgbm_pair in the range of the node (small leaves)
#   diverge ROWS [NODE]        a real difference: on NODE (default 1) change
#                              filler of ROWS accounts of its range, spread
#                              over the range, under a replication origin, so
#                              the subscriptions (origin = none) do not send it.
#                              A later pgbench UPDATE of such a row sends the
#                              whole row and heals it.
#   pk-move ROWS [NODE]        an UPDATE that changes the primary key, on
#                              pgbm_move (pgbench does not change it): on NODE
#                              (default 1) only, under a replication origin,
#                              move ROWS ids from the middle of the table far
#                              to the end. The data then differs by ROWS old
#                              keys (only on the other nodes) and ROWS new keys
#                              (only on NODE): table-diff must find 2 x ROWS.
set -uo pipefail
. /opt/pgbm/vm/common.sh
ACE=/usr/local/bin/ace
W=/var/lib/pgbm/ace
CL=$PGBM_STAND
export ACE_PGSERVICEFILE=$W/pg_service.conf ACE_CONFIG=$W/ace.yaml PGSERVICEFILE=$W/pg_service.conf
exec > >(tee -a "$LOGDIR/scenario.log") 2>&1
trap 'rc=$?; [ $rc -eq 0 ] && echo SCENARIO-OK || echo "SCENARIO-FAILED (exit $rc)"' EXIT
set -e

q() { psql -X -q -v ON_ERROR_STOP=1 "service=$CL.$1" -c "$2"; }
# qs K SQL: as the superuser on node K
qs() { psql -X -q -v ON_ERROR_STOP=1 "host=$(node_ip "$1") dbname=$PGBM_DB user=postgres password=$PGBM_PASSWORD" -c "$2"; }
trees() { ace_tree_tables "$CL.n1"; }
mtree_only() { [ "$ACE_MODE" = mtree ] || { log "$1: mtree only (ACE_MODE=$ACE_MODE)"; exit 1; }; }
scale() { psql -X -tA "service=$CL.n1" -c "SELECT count(*) FROM pgbench_branches"; }
# rundir NAME: a directory for the results of an ACE command
rundir() { local d; d=$W/scenario/$(date +%Y%m%d-%H%M%S)-$1; mkdir -p "$d"; echo "$d"; }
timed() {
    local t0=$EPOCHREALTIME rc=0
    "$@" || rc=$?
    log "$(LC_ALL=C awk -v a="$t0" -v b="$EPOCHREALTIME" 'BEGIN { printf "%.3f", b - a }') s, exit $rc: $*"
    return $rc
}

name=${1:-}
shift || true
log "scenario $name $*"
case $name in
analyze-trees)
    for k in $(seq 1 "$PGBM_NODES"); do
        for t in $(trees); do timed q "n$k" "ANALYZE $t"; done
    done
    ;;
autoanalyze-trees)
    case ${1:?on or off} in
    on) opt="RESET (autovacuum_analyze_threshold)" ;;
    off) opt="SET (autovacuum_analyze_threshold = 2000000000)" ;;
    *) log "on or off"; exit 1 ;;
    esac
    for k in $(seq 1 "$PGBM_NODES"); do
        for t in $(trees); do q "n$k" "ALTER TABLE $t $opt"; done
    done
    ;;
update)
    if [ "$ACE_MODE" = blockmap ]; then
        d=$(rundir "update-blockmap")
        cd "$d"
        timed "$ACE" blockmap update "$CL" > update.log 2>&1 || true
        tail -n 20 update.log
        exit 0
    fi
    t=${1:?table}
    shift
    d=$(rundir "update-$t")
    cd "$d"
    timed "$ACE" mtree update "$@" "$CL" "public.$t" 2>&1 | tail -n 20
    ;;
diff)
    t=${1:?table}
    d=$(rundir "diff-$t")
    cd "$d"
    write_full_config "$W/ace.yaml" "$W/ace-full.yaml"
    mkdir -p stored full
    if [ "$ACE_MODE" = blockmap ]; then
        (cd stored && timed "$ACE" table-diff "$CL" "public.$t" > diff.log 2>&1) || true
    else
        (cd stored && timed "$ACE" mtree table-diff "$CL" "public.$t" > diff.log 2>&1) || true
    fi
    grep "blockmap:" stored/diff.log || true
    tail -n 3 stored/diff.log
    (cd full && export ACE_CONFIG=$W/ace-full.yaml && timed "$ACE" table-diff "$CL" "public.$t" > diff.log 2>&1) || true
    tail -n 3 full/diff.log
    found=0
    for m in "$d"/*/public_"$t"_diffs-*/manifest.json; do
        [ -f "$m" ] || continue
        found=1
        echo "$m: $(jq '[.pairs[]? | (.node1_only // 0) + (.node2_only // 0) + (.changed // 0)] | add // 0' "$m") rows"
    done
    # since pgEdge/ace#303 a diff with no differences writes no result directory
    [ $found -eq 1 ] || echo "no result directory: no differences"
    ;;
rebuild)
    t=${1:?table}
    d=$(rundir "rebuild-$t")
    cd "$d"
    if [ "$ACE_MODE" = blockmap ]; then
        t0=$EPOCHREALTIME
        "$ACE" blockmap build "$CL" "public.$t" > build.log 2>&1 &
        bpid=$!
        paused=0
        while kill -0 "$bpid" 2> /dev/null; do
            if [ "$paused" = 0 ] && grep -q "uses slot" build.log; then
                log "build waits for the slot: pause listen for ${PAUSE:-1} min"
                echo $(($(date +%s) + ${PAUSE:-1} * 60)) > "$W/listen.pause"
                systemctl kill -s USR1 --kill-who=main pgbm-ace
                paused=1
            fi
            sleep 1
        done
        rc=0
        wait "$bpid" || rc=$?
        log "$(LC_ALL=C awk -v a="$t0" -v b="$EPOCHREALTIME" 'BEGIN { printf "%.3f", b - a }') s, exit $rc: blockmap build $t"
        tail -n 8 build.log
        exit $rc
    fi
    timed "$ACE" mtree teardown-table "$CL" "public.$t" > teardown.log 2>&1
    timed "$ACE" mtree build "$CL" "public.$t" > build.log 2>&1
    tail -n 3 build.log
    ;;
kill-listen)
    sig=${1:-KILL}
    pids=$(pgrep -f "$ACE $ACE_MODE listen" || true)
    [ -n "$pids" ] || { log "$ACE_MODE listen is not running"; exit 1; }
    kill -s "$sig" $pids
    log "sent $sig to $ACE_MODE listen ($pids)"
    ;;
pause-listen)
    m=${1:?minutes}
    echo $(($(date +%s) + m * 60)) > "$W/listen.pause"
    systemctl kill -s USR1 --kill-who=main pgbm-ace
    log "$ACE_MODE listen pauses for $m minutes at the next round"
    ;;
diff-storm)
    secs=${1:?seconds}
    par=${2:?parallel loops}
    tabs=${3:-"pgbench_accounts pgbench_branches pgbench_tellers pgbench_history pgbm_pair pgbm_move"}
    d=$(rundir "diff-storm")
    cd "$d"
    echo "time,loop,table,exit_code,seconds,rows,blocks,full_scan,skipped" > storm.csv
    end=$((SECONDS + secs))
    pids=()
    for i in $(seq 1 "$par"); do
        (
            n=0
            while [ $SECONDS -lt $end ]; do
                for t in $tabs; do
                    [ $SECONDS -lt $end ] || break
                    n=$((n + 1))
                    r=$d/l$i-$n-$t
                    mkdir -p "$r"
                    t0=$EPOCHREALTIME
                    rc=0
                    (cd "$r" && "$ACE" table-diff "$CL" "public.$t" > diff.log 2>&1) || rc=$?
                    secs1=$(LC_ALL=C awk -v a="$t0" -v b="$EPOCHREALTIME" 'BEGIN { printf "%.3f", b - a }')
                    rows=0
                    m=$(ls -1 "$r"/public_"$t"_diffs-*/manifest.json 2> /dev/null | head -1 || true)
                    [ -z "$m" ] || rows=$(jq '[.pairs[]? | (.node1_only // 0) + (.node2_only // 0) + (.changed // 0)] | add // 0' "$m")
                    blocks=$(sed -n 's/.*blockmap: \([0-9][0-9]*\) blocks of .* differ.*/\1/p' "$r/diff.log" | tail -1)
                    full=0
                    if grep -q "comparing the whole table" "$r/diff.log"; then full=1; fi
                    skip=$(grep -c "another process reads slot" "$r/diff.log") || skip=0
                    echo "$(date '+%F %T'),$i,$t,$rc,$secs1,$rows,$blocks,$full,$skip" >> storm.csv
                    # keep what is worth a look
                    if { [ $rc -eq 0 ] || [ $rc -eq 3 ]; } && [ -z "$m" ] && [ $full = 0 ]; then rm -rf "$r"; fi
                done
            done
        ) &
        pids+=($!)
    done
    # wait for the loops only: a plain wait also waits for the tee of exec
    wait "${pids[@]}"
    log "diff-storm done: $(($(wc -l < storm.csv) - 1)) diffs in $d"
    awk -F, 'NR > 1 { n++; rc[$4]++; if ($8 == 1) f++; if ($6 > 0) r++; s += $5 }
        END { printf "diffs %d, avg %.2f s, with rows %d, full scans %d; exit codes:", n, s / n, r, f; for (c in rc) printf " %s=%d", c, rc[c]; print "" }' storm.csv
    ;;
burst)
    rows=${1:?rows}
    n=$((100000 * $(scale) / PGBM_NODES))
    [ "$rows" -le "$n" ] || { log "at most $n rows per node"; exit 1; }
    for k in $(seq 1 "$PGBM_NODES"); do
        lo=$(((k - 1) * n + 1))
        timed q "n$k" "UPDATE pgbench_accounts SET abalance = abalance + 1 WHERE aid BETWEEN $lo AND $((lo + rows - 1))" &
    done
    wait $(jobs -p)  # not a plain wait: it also waits for the tee of exec
    ;;
holes)
    n=$((100 * $(scale) / PGBM_NODES))
    for k in $(seq 1 "$PGBM_NODES"); do
        lo=$(((k - 1) * n + 1))
        timed q "n$k" "DELETE FROM pgbm_pair WHERE k1 BETWEEN $lo AND $((lo + n - 1)) AND k1 % 10 <> 0" &
    done
    wait $(jobs -p)  # not a plain wait: it also waits for the tee of exec
    ;;
diverge)
    rows=${1:?rows}
    k=${2:-1}
    n=$((100000 * $(scale) / PGBM_NODES))
    [ "$rows" -le "$n" ] || { log "at most $n rows per node"; exit 1; }
    lo=$(((k - 1) * n + 1))
    stride=$((n / rows))
    qs "$k" "SELECT pg_replication_origin_create('pgbm_diverge') WHERE NOT EXISTS (SELECT FROM pg_replication_origin WHERE roname = 'pgbm_diverge')"
    timed qs "$k" "SELECT pg_replication_origin_session_setup('pgbm_diverge');
        UPDATE pgbench_accounts SET filler = 'diverged ' || now()
        WHERE aid IN (SELECT $lo + i * $stride FROM generate_series(0, $rows - 1) i)"
    log "n$k: $rows accounts changed only there (aid $lo, step $stride)"
    ;;
pk-move)
    rows=${1:?rows}
    k=${2:-1}
    total=$((10000 * $(scale)))
    [ "$rows" -le $((total / 2)) ] || { log "at most $((total / 2)) rows"; exit 1; }
    now=$(date +%s)
    first=$((1 + now * 7919 % (total - rows)))
    shift_by=$((10000000 * (1 + now % 100)))
    qs "$k" "SELECT pg_replication_origin_create('pgbm_diverge') WHERE NOT EXISTS (SELECT FROM pg_replication_origin WHERE roname = 'pgbm_diverge')"
    timed qs "$k" "SELECT pg_replication_origin_session_setup('pgbm_diverge');
        UPDATE pgbm_move SET id = id + $shift_by WHERE id BETWEEN $first AND $((first + rows - 1))"
    log "n$k: ids $first..$((first + rows - 1)) moved to +$shift_by only there; expect 2 x $rows rows in table-diff"
    ;;
*)
    sed -n '2,40p' "$0"
    exit 1
    ;;
esac
