#!/bin/bash
# Every 5 s: take the last progress line of pgbench (-P 5) and write it as
# metrics for the node_exporter textfile collector. When the log has not
# changed for 15 s, pgbench is not running: TPS = 0.
. /opt/pgbm/vm/common.sh
logf=$LOGDIR/pgbench.log
out=$TEXTFILE_DIR/pgbench.prom
while true; do
    now=$(date +%s)
    mtime=$(stat -c %Y "$logf" 2>/dev/null || echo 0)
    line=$(tail -n 20 "$logf" 2>/dev/null | grep '^progress:' | tail -1)
    if [ -z "$line" ] || [ $((now - mtime)) -gt 15 ]; then
        line="progress: 0 s, 0 tps, lat 0 ms stddev 0, 0 failed, lag 0 ms"
        running=0
    else
        running=1
    fi
    echo "$line" | awk -v running="$running" '
        {
            tps = 0; lat = 0; lag = 0; failed = 0
            for (i = 1; i <= NF; i++) {
                if ($i == "tps,") tps = $(i - 1)
                if ($i == "lat") lat = $(i + 1)
                if ($i == "lag") lag = $(i + 1)
                if ($i == "failed,") failed = $(i - 1)
            }
            print "# HELP pgbench_running 1 while pgbench writes progress"
            print "# TYPE pgbench_running gauge"
            print "pgbench_running " running
            print "# HELP pgbench_tps transactions per second of the last 5 s"
            print "# TYPE pgbench_tps gauge"
            print "pgbench_tps " tps
            print "# HELP pgbench_latency_ms average latency of the last 5 s"
            print "# TYPE pgbench_latency_ms gauge"
            print "pgbench_latency_ms " lat
            print "# HELP pgbench_schedule_lag_ms delay behind the -R schedule; grows when the node cannot keep the rate"
            print "# TYPE pgbench_schedule_lag_ms gauge"
            print "pgbench_schedule_lag_ms " lag
            print "# HELP pgbench_failed failed transactions of the last 5 s"
            print "# TYPE pgbench_failed gauge"
            print "pgbench_failed " failed
        }' > "$out.tmp" && mv "$out.tmp" "$out"
    sleep 5
done
