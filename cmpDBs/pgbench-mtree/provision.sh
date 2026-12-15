#!/bin/bash
# Laptop: create the VMs (CLOUD=gce) or check them (CLOUD=hosts), build ACE
# for linux/amd64, copy the stand files and start the setup of every VM in
# the background (PostgreSQL, exporters, Prometheus, Grafana; about 5
# minutes). Then wait for SETUP-OK with ./status.sh and run ./stand.sh.
# A later run only updates the scripts on the VMs, the dashboard and the
# Prometheus targets; it does not run the setup again.
#   [BG=1] provision.sh
set -euo pipefail
PGBM_HOME=$(cd "$(dirname "$0")" && pwd)
. "$PGBM_HOME/env.sh"
job provision "$@"

cloud_check
[ "$SCALE" -ge "$NODES" ] || die "SCALE ($SCALE) must be >= NODES ($NODES)"
cidr=$(cloud_subnet_cidr)
[ -n "$cidr" ] || die "no subnet CIDR"

for r in $(all_roles); do cloud_create "$r"; done
cloud_open_ports

# Passwords. The stand keeps them in /etc/pgbm/stand.env of every VM. When
# this machine has no copy (another laptop, another session), take them from
# ctl; make new ones only for a new stand. A wrong guess here would give the
# VMs passwords that the roles and Grafana do not have.
mkdir -p "$SECRETS"
chmod 700 "$SECRETS"
if [ ! -s "$SECRETS/db-password" ] || [ ! -s "$SECRETS/grafana-password" ]; then
    out=""
    for i in $(seq 1 12); do
        out=$(vm_ssh ctl 'sudo cat /etc/pgbm/stand.env 2> /dev/null; echo PGBM-READ' 2> /dev/null || true)
        case $out in *PGBM-READ*) break ;; esac
        log "ctl not reachable yet ($i)"
        sleep 10
    done
    case $out in *PGBM-READ*) ;; *) die "cannot read the passwords of the stand from ctl" ;; esac
    db=$(echo "$out" | sed -n 's/^PGBM_PASSWORD=//p')
    gf=$(echo "$out" | sed -n 's/^PGBM_GRAFANA_PASSWORD=//p')
    if [ -n "$db" ] && [ -n "$gf" ]; then
        log "passwords taken from ctl"
    else
        db=$(openssl rand -hex 12)
        gf=$(openssl rand -hex 12)
        log "new stand: new passwords"
    fi
    printf '%s' "$db" > "$SECRETS/db-password"
    printf '%s' "$gf" > "$SECRETS/grafana-password"
    chmod 600 "$SECRETS"/*
fi

tmp=$(mktemp -d)
trap 'rc=$?; rm -rf "$tmp"; [ $rc -eq 0 ] && echo "$JOB_NAME-OK" || echo "$JOB_NAME-FAILED (exit $rc)"' EXIT

# ACE binary
if [ -n "$ACE_BIN" ]; then
    cp "$ACE_BIN" "$tmp/ace"
    ace_commit=$(basename "$ACE_BIN")
else
    (cd "$ACE_SRC" && GOOS=linux GOARCH=amd64 CGO_ENABLED=0 go build -o "$tmp/ace" ./cmd/ace)
    ace_commit=$(git -C "$ACE_SRC" describe --always --dirty)
fi
log "ACE binary: $ace_commit"

node_ips=""
for r in $(node_roles); do node_ips="$node_ips${node_ips:+ }$(cloud_internal_ip "$r")"; done
ctl_ip=$(cloud_internal_ip ctl)
ctl_ext=$(cloud_external_ip ctl)

# settings of the stand, the same on every VM (vm/common.sh reads them)
cat > "$tmp/stand.env" <<ENV
PGBM_STAND=$STAND
PGBM_NODES=$NODES
PGBM_NODE_IPS="$node_ips"
PGBM_CTL_IP=$ctl_ip
PGBM_CTL_EXTERNAL_IP=$ctl_ext
PGBM_CIDR=$cidr
PG_MAJOR=$PG_MAJOR
PGBM_SLOT_WAL_KEEP=$SLOT_WAL_KEEP
PGBM_PASSWORD=$(cat "$SECRETS/db-password")
PGBM_GRAFANA_PASSWORD=$(cat "$SECRETS/grafana-password")
PGBM_ACE_COMMIT=$ace_commit
ENV
COPYFILE_DISABLE=1 tar -C "$PGBM_HOME" -czf "$tmp/pgbm.tgz" --no-xattrs --exclude=.DS_Store vm
log "nodes: $node_ips; ctl: $ctl_ip; clients from $cidr"

for r in $(all_roles); do
    # the role of the VM and its address: no guess from the host name
    mkdir -p "$tmp/$r"
    if [ "$r" = ctl ]; then ip=$ctl_ip; else ip=$(echo "$node_ips" | cut -d' ' -f"${r#n}"); fi
    printf 'PGBM_SELF=%s\nPGBM_MY_IP=%s\n' "$r" "$ip" > "$tmp/$r/self.env"
    files=("$tmp/stand.env" "$tmp/$r/self.env" "$tmp/pgbm.tgz")
    [ "$r" = ctl ] && files+=("$tmp/ace")
    ok=""
    for i in $(seq 1 12); do
        vm_scp "$r" "${files[@]}" 2> /dev/null && { ok=1; break; }
        log "$r: copy failed, again in 10 s ($i)"
        sleep 10
    done
    [ -n "$ok" ] || die "$r: cannot copy the files"
    vm_ssh "$r" 'sudo mkdir -p /etc/pgbm /opt/pgbm && sudo install -m 600 ~/stand.env ~/self.env /etc/pgbm/ && sudo rm -rf /opt/pgbm/vm && sudo tar --no-same-owner -C /opt/pgbm -xzf ~/pgbm.tgz && sudo chmod -R a+rX,go-w /opt/pgbm && rm ~/stand.env ~/self.env ~/pgbm.tgz && { test ! -f ~/ace || { sudo install -m 755 ~/ace /usr/local/bin/ace && rm ~/ace; }; }'
    # setup runs once per VM: /var/log/pgbm-setup.log marks a started setup
    if [ "$(vm_ssh "$r" 'test -f /var/log/pgbm-setup.log && echo yes')" = yes ]; then
        if [ "$r" = ctl ]; then
            vm_ssh ctl 'sudo bash /opt/pgbm/vm/refresh-ctl.sh'
        else
            # the exporter reads its queries at start only
            vm_ssh "$r" 'test "$(sudo tail -1 /var/log/pgbm-setup.log)" != SETUP-OK || sudo systemctl restart prometheus-postgres-exporter'
        fi
        log "$r: setup already started; files updated"
        continue
    fi
    role=node
    [ "$r" = ctl ] && role=ctl
    # nothing of the background job may keep the ssh session open
    vm_ssh "$r" "sudo touch /var/log/pgbm-setup.log; sudo setsid nohup bash /opt/pgbm/vm/setup-$role.sh > /dev/null 2>&1 < /dev/null &"
    log "$r: setup started (/var/log/pgbm-setup.log)"
done
echo "wait for SETUP-OK on every VM: ./status.sh"
