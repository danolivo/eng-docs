#!/bin/bash
# Laptop: wait for a script started with BG=1.
#   wait.sh NAME [SECONDS]
# Waits at most SECONDS (default 50) for NAME-OK or NAME-FAILED in
# logs/NAME.log, then prints the end of the log. Exit code: 0 done and OK,
# 1 done and FAILED, 2 still running.
PGBM_HOME=$(cd "$(dirname "$0")" && pwd)
name=${1:?usage: wait.sh NAME [SECONDS]}
secs=${2:-50}
f=$PGBM_HOME/logs/$name.log
up=$(echo "$name" | tr '[:lower:]' '[:upper:]')
[ -f "$f" ] || { echo "no $f"; exit 1; }
end=$((SECONDS + secs))
while [ $SECONDS -lt $end ]; do
    grep -q -E "^$up-(OK|FAILED)" "$f" && break
    sleep 5
done
tail -n 15 "$f"
grep -q "^$up-OK" "$f" && exit 0
grep -q "^$up-FAILED" "$f" && exit 1
echo "($name is still running)"
exit 2
