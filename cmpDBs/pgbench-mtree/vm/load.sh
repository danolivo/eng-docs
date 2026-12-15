#!/bin/bash
# Database node: the pgbench load as the systemd unit pgbm-load.
#   load.sh start | stop | status
# start takes CLIENTS, RATE and DURATION from /etc/pgbm/run.env; the scale
# comes from the database, so the ranges of the nodes always match the data.
set -euo pipefail
. /opt/pgbm/vm/common.sh

case ${1:-status} in
start)
    if systemctl is-active -q pgbm-load; then
        echo "$SELF: pgbm-load is already running"
        exit 1
    fi
    systemctl reset-failed pgbm-load 2>/dev/null || true
    [ -f "$LOGDIR/pgbench.log" ] && mv "$LOGDIR/pgbench.log" "$LOGDIR/pgbench.$(date +%Y%m%d-%H%M%S).log"
    scale=$(lpsql -d "$PGBM_DB" -tAc "SELECT count(*) FROM pgbench_branches")
    threads=$(( CLIENTS < $(nproc) ? CLIENTS : $(nproc) ))
    # bench.sql and, PAIR_WEIGHT percent of the time, pair.sql
    scripts=(-f "$VMDIR/bench.sql@$((100 - ${PAIR_WEIGHT:-0}))")
    [ "${PAIR_WEIGHT:-0}" -gt 0 ] && scripts+=(-f "$VMDIR/pair.sql@$PAIR_WEIGHT")
    rate=()
    [ "$RATE" -gt 0 ] && rate=(-R "$RATE")
    # -n: no vacuum before the run; it would also truncate pgbench_history,
    # and the TRUNCATE would go to the other nodes
    systemd-run --unit=pgbm-load --uid=postgres --gid=postgres \
        -p StandardOutput="append:$LOGDIR/pgbench.log" \
        -p StandardError="append:$LOGDIR/pgbench.log" \
        "$PGBIN/pgbench" -n -M prepared -h /var/run/postgresql -U bench \
        -s "$scale" -c "$CLIENTS" -j "$threads" -T "$DURATION" -P 5 "${rate[@]}" \
        "${scripts[@]}" -D node="$(self_index)" -D nnodes="$PGBM_NODES" \
        "$PGBM_DB"
    log "$SELF: load started: scale $scale, $CLIENTS clients, rate ${RATE:-0}/s, $DURATION s"
    ;;
stop)
    systemctl stop pgbm-load 2>/dev/null || true
    log "$SELF: load stopped"
    ;;
status)
    echo "$SELF: pgbm-load $(systemctl is-active pgbm-load || true); $(grep '^progress:' "$LOGDIR/pgbench.log" 2>/dev/null | tail -1)"
    ;;
esac
