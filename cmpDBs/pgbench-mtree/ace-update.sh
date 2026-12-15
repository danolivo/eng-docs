#!/bin/bash
# Laptop: put another ACE binary on the control VM, for example of a
# branch: ACE_SRC=~/pgedge/ace-298 ./ace-update.sh. It stops the ACE loop;
# then ./run.sh (or reset.sh + stand.sh + run.sh for a clean database).
set -euo pipefail
PGBM_HOME=$(cd "$(dirname "$0")" && pwd)
. "$PGBM_HOME/env.sh"
job ace-update "$@"
tmp=$(mktemp -d)
trap 'rc=$?; rm -rf "$tmp"; [ $rc -eq 0 ] && echo "$JOB_NAME-OK" || echo "$JOB_NAME-FAILED (exit $rc)"' EXIT
if [ -n "$ACE_BIN" ]; then
    cp "$ACE_BIN" "$tmp/ace"
    commit=$(basename "$ACE_BIN")
else
    (cd "$ACE_SRC" && GOOS=linux GOARCH=amd64 CGO_ENABLED=0 go build -o "$tmp/ace" ./cmd/ace)
    commit=$(git -C "$ACE_SRC" describe --always --dirty)
fi
vm_scp ctl "$tmp/ace"
vm_ssh ctl "sudo systemctl stop pgbm-ace; sudo install -m 755 ~/ace /usr/local/bin/ace && rm ~/ace && sudo sed -i 's/^PGBM_ACE_COMMIT=.*/PGBM_ACE_COMMIT=$commit/' /etc/pgbm/stand.env && sudo bash /opt/pgbm/vm/api-setup.sh"
log "ACE $commit installed on ctl; the ACE loop is stopped, start a run with ./run.sh"
