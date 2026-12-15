#!/bin/bash
# Control VM: the ACE side of the test, as the unit pgbm-ace. G is the
# command group of ACE_MODE: mtree or blockmap.
#   1. wait ACE_START_DELAY seconds (the load is already running);
#   2. teardown of both groups (a clean start), G init, G build of each table;
#   3. G listen in the background (LISTEN=0: no listen; then every
#      table-diff reads the slot itself); LISTEN_ARGS go to G listen;
#   4. every DIFF_INTERVAL seconds: mtree table-diff (mtree) or table-diff
#      (blockmap: it uses the block lists) of each table; when a diff finds
#      rows, table-rerun of its result after RERUN_DELAY seconds.
# Each step goes to the log and to metrics for node_exporter (ace.prom).
# Every diff adds a line to diffs.csv; the result directories of the diffs
# that found rows stay in runs/.
#
# PGBM_LOCAL=1 runs it outside the stand: the caller sets ACE, ACE_WORK,
# TEXTFILE_DIR, PGBM_STAND and the run settings, and puts ace.yaml and
# pg_service.conf into ACE_WORK.
set -uo pipefail
export LC_ALL=C
if [ -z "${PGBM_LOCAL:-}" ]; then
    . /opt/pgbm/vm/common.sh
else
    . "$(dirname "$0")/ace-mode.sh"
fi
G=$ACE_MODE
ACE=${ACE:-/usr/local/bin/ace}
W=${ACE_WORK:-/var/lib/pgbm/ace}
CL=$PGBM_STAND
TABLES=${TABLES:-"pgbench_accounts pgbench_branches pgbench_tellers pgbench_history pgbm_pair pgbm_move"}
PROM=$TEXTFILE_DIR/ace.prom
export ACE_PGSERVICEFILE=$W/pg_service.conf ACE_CONFIG=$W/ace.yaml PGSERVICEFILE=$W/pg_service.conf

log() { echo "== $(date '+%F %T') $*"; }
# seconds since a value of EPOCHREALTIME, with milliseconds
elapsed() { LC_ALL=C awk -v a="$1" -v b="$EPOCHREALTIME" 'BEGIN { printf "%.3f", b - a }'; }

mkdir -p "$W/runs"
cd "$W" || exit 1

if [ -z "${PGBM_LOCAL:-}" ]; then
    # ace.yaml of this ACE version, with the cluster and the connection cap
    "$ACE" config init --path ace.yaml --force > /dev/null
    awk -v mc="$ACE_MAX_CONN" -v cl="$CL" -v ks="${KEEP_SEQSCAN:-false}" '
        /^[A-Za-z_]+:/ { top = $1 }
        /^default_cluster:/ { print "default_cluster: \"" cl "\""; next }
        top == "postgres:" && /^  keep_server_seqscan:/ { print "  keep_server_seqscan: " ks; next }
        top == "mtree:" && /^  max_connections:/ { print "  max_connections: " mc; next }
        { print }' ace.yaml > ace.yaml.tmp && mv ace.yaml.tmp ace.yaml
    write_pg_service "$W/pg_service.conf"
fi
# the same settings without a block list: a full table-diff
write_full_config ace.yaml ace-full.yaml
# one diffs.csv per run; the file of the run before keeps its start time
[ -f diffs.csv ] && mv diffs.csv "diffs-$(date -r diffs.csv +%Y%m%d-%H%M%S).csv"
# blocks: blocks that differ (blockmap; empty for mtree); full_scan: 1 when
# table-diff compared the whole table instead of the differing blocks
echo "time,table,exit_code,seconds,rows,confirmed_rows,cdc_skipped_nodes,result,blocks,full_scan" > diffs.csv
# blockmap: dirty and all blocks of each block list, every BLOCKS_SAMPLE s
[ -f blocks.csv ] && mv blocks.csv "blocks-$(date -r blocks.csv +%Y%m%d-%H%M%S).csv"
echo "time,node,table,dirty,blocks" > blocks.csv

# ---- metrics -------------------------------------------------------------
declare -A build_s build_ok diff_s diff_rc diff_rows diff_conf diff_skip diff_runs diff_err diff_ts diff_blocks diff_full diff_inc
LISTEN=${LISTEN:-1}
LISTEN_ARGS=${LISTEN_ARGS:-}
BLOCKS_SAMPLE=${BLOCKS_SAMPLE:-15}
sampler_pid=""
phase=0          # 0 wait, 1 init, 2 build, 3 listen + diffs, 4 stopped
listen_up=0
listen_restarts=0
listen_pid=""
for t in $TABLES; do
    build_s[$t]=0; build_ok[$t]=0; diff_s[$t]=0; diff_rc[$t]=0; diff_rows[$t]=0
    diff_conf[$t]=0; diff_skip[$t]=0; diff_runs[$t]=0; diff_err[$t]=0; diff_ts[$t]=0
    diff_blocks[$t]=0; diff_full[$t]=0; diff_inc[$t]=0
done

write_metrics() {
    {
        echo "# TYPE ace_info gauge"
        echo "ace_info{version=\"${PGBM_ACE_COMMIT:-unknown}\",mode=\"$G\"} 1"
        echo "# HELP ace_phase 0 wait, 1 init, 2 build, 3 listen and diffs, 4 stopped"
        echo "# TYPE ace_phase gauge"
        echo "ace_phase $phase"
        echo "# TYPE ace_mtree_listen_up gauge"
        echo "ace_mtree_listen_up $listen_up"
        echo "# TYPE ace_mtree_listen_restarts_total counter"
        echo "ace_mtree_listen_restarts_total $listen_restarts"
        local m
        for m in build_seconds:build_s:gauge build_ok:build_ok:gauge \
                 diff_seconds:diff_s:gauge diff_exit_code:diff_rc:gauge \
                 diff_rows:diff_rows:gauge diff_confirmed_rows:diff_conf:gauge \
                 diff_cdc_skipped_nodes:diff_skip:gauge diff_runs_total:diff_runs:counter \
                 diff_errors_total:diff_err:counter diff_last_timestamp_seconds:diff_ts:gauge \
                 diff_blocks:diff_blocks:gauge diff_full_scans_total:diff_full:counter \
                 diff_incomplete_total:diff_inc:counter; do
            local name=${m%%:*} rest=${m#*:}
            local arr=${rest%%:*} type=${rest#*:}
            echo "# TYPE ace_mtree_$name $type"
            local -n a=$arr
            for t in $TABLES; do echo "ace_mtree_$name{table=\"$t\"} ${a[$t]}"; done
            unset -n a
        done
    } > "$PROM.tmp" && mv "$PROM.tmp" "$PROM"
}

stop_all() {
    log "stop"
    [ -n "$sampler_pid" ] && kill "$sampler_pid" 2>/dev/null
    if [ -n "$listen_pid" ]; then
        kill -TERM "$listen_pid" 2>/dev/null
        wait "$listen_pid" 2>/dev/null
    fi
    listen_up=0
    phase=4
    write_metrics
    exit 0
}
trap stop_all TERM INT
# SIGUSR1: start listen again at once, not counted as a restart (plans.sh:
# new sessions of listen take the new auto_explain setting of the role)
want_listen_restart=0
trap 'want_listen_restart=1' USR1
# scenario pause-listen writes the end of the pause (epoch) here
PAUSE_FILE=$W/listen.pause

# sleep that a signal can break
pause() { sleep "$1" & wait $!; }

start_listen() {
    [ "$LISTEN" = 1 ] || return 0
    local args=()
    [ "$G" = blockmap ] && [ -n "$LISTEN_ARGS" ] && read -ra args <<< "${LISTEN_ARGS//,/ }"
    "$ACE" "$G" listen ${args[@]+"${args[@]}"} "$CL" >> "$W/listen.log" 2>&1 &
    listen_pid=$!
    listen_up=1
    log "$G listen started, pid $listen_pid${LISTEN_ARGS:+ ($LISTEN_ARGS)}"
}

# blockmap: count the dirty blocks of every block list on every node; to
# blocks.csv and to ace-blocks.prom
sample_blocks() {
    local k t bt line prom=$TEXTFILE_DIR/ace-blocks.prom
    declare -A btab
    while true; do
        {
            echo "# TYPE ace_blockmap_dirty_blocks gauge"
            echo "# TYPE ace_blockmap_blocks gauge"
            for k in $(seq 1 "$PGBM_NODES"); do
                for t in $TABLES; do
                    bt=${btab[$k.$t]:-}
                    if [ -z "$bt" ]; then
                        bt=$(ace_tree_table "$CL.n$k" "$t")
                        [ -n "$bt" ] && btab[$k.$t]=$bt
                    fi
                    [ -n "$bt" ] || continue
                    line=$(psql -X -tA -F' ' "service=$CL.n$k" -c "SELECT count(*) FILTER (WHERE dirty), count(*) FROM $bt" 2>/dev/null) || { unset "btab[$k.$t]"; continue; }
                    [ -n "$line" ] || continue
                    echo "$(date '+%F %T'),n$k,$t,${line% *},${line#* }" >> "$W/blocks.csv"
                    echo "ace_blockmap_dirty_blocks{node=\"n$k\",table=\"$t\"} ${line% *}"
                    echo "ace_blockmap_blocks{node=\"n$k\",table=\"$t\"} ${line#* }"
                done
            done
        } > "$prom.tmp" && mv "$prom.tmp" "$prom"
        sleep "$BLOCKS_SAMPLE"
    done
}

# rows of a result directory: the sum over the node pairs
result_rows() {
    jq '[.pairs[]? | (.node1_only // 0) + (.node2_only // 0) + (.changed // 0)] | add // 0' "$1/manifest.json" 2>/dev/null || echo 0
}

diff_table() {
    local t=$1 dir rc t0 secs res rows=0 conf=0 skip=0 rerun blocks="" full=0
    dir=$W/runs/$(date +%Y%m%d-%H%M%S)-$t
    mkdir -p "$dir"
    t0=$EPOCHREALTIME
    if [ "$G" = blockmap ]; then
        (cd "$dir" && "$ACE" table-diff "$CL" "public.$t" > diff.log 2>&1)
    else
        (cd "$dir" && "$ACE" mtree table-diff "$CL" "public.$t" > diff.log 2>&1)
    fi
    rc=$?
    secs=$(elapsed "$t0")
    res=$(ls -1d "$dir"/public_"$t"_diffs-*/ 2>/dev/null | head -1)
    res=${res%/}
    # Since pgEdge/ace#303 a diff with no differences writes no result
    # directory: then the rows are 0. The nodes without own CDC drain (slot
    # held by listen) come from the warning that ACE writes for each of
    # them, which every ACE version writes, with or without a result.
    [ -n "$res" ] && rows=$(result_rows "$res")
    if [ "$G" = blockmap ]; then
        skip=$(grep -c "another process reads slot" "$dir/diff.log" 2>/dev/null) || skip=0
    else
        skip=$(grep -c "skipping this node's CDC drain" "$dir/diff.log" 2>/dev/null) || skip=0
    fi
    if [ "$G" = blockmap ]; then
        # "blockmap: N blocks of T differ"; "comparing the whole table" when
        # table-diff did not use the block list
        blocks=$(sed -n 's/.*blockmap: \([0-9][0-9]*\) blocks of .* differ.*/\1/p' "$dir/diff.log" | tail -1)
        grep -q "comparing the whole table" "$dir/diff.log" && full=1
        diff_blocks[$t]=${blocks:-0}
        diff_full[$t]=$((diff_full[$t] + full))
    fi
    # exit 3: the diff is complete only up to the changes that listen has
    # marked (or applied) so far: an expected result while listen runs
    if [ "$rc" -eq 3 ]; then
        diff_inc[$t]=$((diff_inc[$t] + 1))
    elif [ "$rc" -ne 0 ] && [ -z "$res" ]; then
        diff_err[$t]=$((diff_err[$t] + 1))
        log "$t: table-diff FAILED (exit $rc), see $dir/diff.log"
    fi
    # rows found: read them again later; what is still different stays
    if [ "$rows" -gt 0 ] && [ "$RERUN_DELAY" -gt 0 ]; then
        pause "$RERUN_DELAY"
        (cd "$dir" && "$ACE" table-rerun --diff-file="$res" "$CL" > rerun.log 2>&1)
        rerun=$(ls -1d "$dir"/public_"$t"_diffs-*/ 2>/dev/null | grep -v "^$res/\$" | tail -1)
        rerun=${rerun%/}
        [ -n "$rerun" ] && conf=$(result_rows "$rerun")
    fi
    diff_s[$t]=$secs; diff_rc[$t]=$rc; diff_rows[$t]=$rows; diff_conf[$t]=$conf
    diff_skip[$t]=$skip; diff_runs[$t]=$((diff_runs[$t] + 1)); diff_ts[$t]=$(date +%s)
    echo "$(date '+%F %T'),$t,$rc,$secs,$rows,$conf,$skip,${res:+$dir},$blocks,$full" >> "$W/diffs.csv"
    log "$t: exit $rc, ${secs} s, rows $rows, after rerun $conf, cdc skipped $skip${blocks:+, blocks $blocks}$([ $full = 1 ] && echo ', FULL SCAN')"
    # keep only the runs with something to look at
    if { [ "$rc" -eq 0 ] || [ "$rc" -eq 3 ]; } && [ -z "$res" ] && [ "$full" = 0 ]; then rm -rf "$dir"; fi
}

# ---- the run ---------------------------------------------------------------
write_metrics
log "start: cluster $CL, mode $G, listen $LISTEN ${LISTEN_ARGS:+($LISTEN_ARGS) }, ACE ${PGBM_ACE_COMMIT:-?}, delay ${ACE_START_DELAY}s, diff every ${DIFF_INTERVAL}s, block size ${BLOCK_SIZE:-default}, keep_server_seqscan ${KEEP_SEQSCAN:-false}"
pause "$ACE_START_DELAY"

phase=1; write_metrics
# both groups: a slot of the other group from an earlier run would keep WAL
"$ACE" mtree teardown "$CL" > teardown.log 2>&1 || log "mtree teardown: exit $? (no ACE objects?)"
"$ACE" blockmap teardown --force "$CL" >> teardown.log 2>&1 || log "blockmap teardown: exit $? (no blockmap objects, or an ACE without blockmap)"
if ! "$ACE" "$G" init "$CL" > init.log 2>&1; then
    log "$G init FAILED, see $W/init.log"
    cat init.log
    phase=4; write_metrics
    exit 1
fi
log "$G init done"

phase=2; write_metrics
build_args=()
if [ -n "${BLOCK_SIZE:-}" ]; then
    if [ "$G" = blockmap ]; then
        build_args=(--block-size "$BLOCK_SIZE")
    else
        build_args=(-b "$BLOCK_SIZE")
        [ "$BLOCK_SIZE" -lt 1000 ] && build_args+=(--override-block-size)
    fi
fi
for t in $TABLES; do
    t0=$EPOCHREALTIME
    if "$ACE" "$G" build ${build_args[@]+"${build_args[@]}"} "$CL" "public.$t" > "build-$t.log" 2>&1; then
        build_ok[$t]=1
    else
        log "$G build $t FAILED, see $W/build-$t.log"
    fi
    build_s[$t]=$(elapsed "$t0")
    log "$G build $t: ${build_s[$t]} s"
    write_metrics
done

# statistics of the tree tables right after build (hypothesis H1)
for k in $(seq 1 "$PGBM_NODES"); do
    for t in $TABLES; do
        tt=$(ace_tree_table "$CL.n$k" "$t")
        [ -n "$tt" ] || continue
        case ${TREE_ANALYZE:-auto} in
        now) psql -X -q "service=$CL.n$k" -c "ANALYZE $tt" ;;
        # autovacuum still vacuums the table; only its ANALYZE never comes
        never) psql -X -q "service=$CL.n$k" -c "ALTER TABLE $tt SET (autovacuum_analyze_threshold = 2000000000)" ;;
        esac
    done
done
log "tree tables after build: TREE_ANALYZE=${TREE_ANALYZE:-auto}"

phase=3
start_listen
if [ "$G" = blockmap ]; then
    sample_blocks &
    sampler_pid=$!
fi
write_metrics
paused=0
while true; do
    round=$SECONDS
    if [ "$want_listen_restart" = 1 ]; then
        want_listen_restart=0
        kill -TERM "$listen_pid" 2>/dev/null
        wait "$listen_pid" 2>/dev/null
        log "$G listen stopped on request"
        start_listen
    fi
    if [ -f "$PAUSE_FILE" ] && [ "$(date +%s)" -lt "$(cat "$PAUSE_FILE")" ]; then
        if [ "$paused" = 0 ]; then
            kill -TERM "$listen_pid" 2>/dev/null
            wait "$listen_pid" 2>/dev/null
            paused=1
            listen_up=0
            log "$G listen paused until $(date -d @"$(cat "$PAUSE_FILE")" '+%T')"
        fi
    elif [ "$paused" = 1 ]; then
        paused=0
        rm -f "$PAUSE_FILE"
        log "pause of $G listen ended"
        start_listen
    elif [ "$LISTEN" = 1 ] && ! kill -0 "$listen_pid" 2>/dev/null; then
        wait "$listen_pid"
        log "$G listen ended with exit $?; see $W/listen.log; start again"
        listen_restarts=$((listen_restarts + 1))
        start_listen
    fi
    for t in $TABLES; do
        [ "${build_ok[$t]}" -eq 1 ] && diff_table "$t"
        write_metrics
    done
    left=$((DIFF_INTERVAL - (SECONDS - round)))
    # a signal (USR1) breaks the pause; the loop then starts a new round
    [ "$left" -gt 0 ] && [ "$want_listen_restart" = 0 ] && pause "$left"
done
