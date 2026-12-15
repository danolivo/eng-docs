#!/bin/bash
# Database node: plans of ACE with auto_explain, for the role ace only.
#   plans-node.sh on [MS]       log plans of statements of ace that take MS
#                               ms or more (default 0: all); new sessions
#   plans-node.sh off           stop logging plans (new sessions)
#   plans-node.sh reset         pg_stat_statements_reset(), new log file,
#                               old log files removed
#   plans-node.sh report [ARGS] plans.py on the log files (see plans.py)
# Root, from plans.sh on the laptop.
set -euo pipefail
. /opt/pgbm/vm/common.sh

case ${1:-report} in
on)
    lpsql -d "$PGBM_DB" -c "ALTER ROLE ace IN DATABASE $PGBM_DB SET auto_explain.log_min_duration = ${2:-0}"
    log "$SELF: plans of ace from ${2:-0} ms (new sessions)"
    ;;
off)
    lpsql -d "$PGBM_DB" -c "ALTER ROLE ace IN DATABASE $PGBM_DB RESET auto_explain.log_min_duration"
    log "$SELF: plans of ace off (new sessions)"
    ;;
reset)
    lpsql -d "$PGBM_DB" -tAc "SELECT pg_stat_statements_reset()" > /dev/null
    lpsql -tAc "SELECT pg_rotate_logfile()" > /dev/null
    sleep 1
    dir=$(lpsql -tAc "SELECT current_setting('data_directory') || '/' || current_setting('log_directory')")
    keep_json=$(basename "$(lpsql -tAc "SELECT pg_current_logfile('jsonlog')")")
    keep_txt=$(basename "$(lpsql -tAc "SELECT pg_current_logfile('stderr')")")
    find "$dir" -maxdepth 1 -type f \( -name '*.json' -o -name '*.log' \) \
        ! -name "$keep_json" ! -name "$keep_txt" -delete
    log "$SELF: pg_stat_statements reset, old log files removed"
    ;;
report)
    shift || true
    python3 "$VMDIR/plans.py" "$@"
    ;;
*)
    echo "usage: plans-node.sh on [MS] | off | reset | report [ARGS]"
    exit 1
    ;;
esac
