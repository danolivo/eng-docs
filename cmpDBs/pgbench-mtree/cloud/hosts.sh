# shellcheck shell=bash
# Provider: VMs that you made yourself, in any cloud or on bare metal.
# HOSTS_FILE lists them (see hosts.conf.example): one line per VM
#   ROLE  INTERNAL_IP  SSH_TARGET  [EXTERNAL_IP]
# and one line
#   cidr  SUBNET_CIDR
# ROLE is n1..nN or ctl. The VMs run Debian 12 or Ubuntu 22.04/24.04, the
# ssh user has sudo without a password, the nodes and ctl reach each other
# on the internal addresses (ports 5432, 9100, 9187), and ports 3000
# (Grafana) and 5000 (ACE HTTP API) of ctl are open for their users.

[ -f "$HOSTS_FILE" ] || die "CLOUD=hosts needs $HOSTS_FILE (see hosts.conf.example)"
NODES=$(awk '$1 ~ /^n[0-9]+$/ {c++} END {print c + 0}' "$HOSTS_FILE")
[ "$NODES" -ge 1 ] || die "no nodes (n1, n2, ...) in $HOSTS_FILE"

hosts_field() {
    awk -v r="$1" -v f="$2" '$1 == r {print $f; exit}' "$HOSTS_FILE"
}

SSH_OPTS=${SSH_OPTS:-"-o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=15"}

cloud_check() {
    local r
    for r in $(all_roles); do
        [ -n "$(hosts_field "$r" 3)" ] || die "no line for $r in $HOSTS_FILE"
    done
}
cloud_exists() { [ -n "$(hosts_field "$1" 3)" ]; }
cloud_create() { cloud_exists "$1" || die "no line for $1 in $HOSTS_FILE"; }
cloud_open_ports() { log "CLOUD=hosts: open ports 3000 (Grafana) and 5000 (ACE API) of ctl yourself"; }
cloud_subnet_cidr() { hosts_field cidr 2; }
cloud_internal_ip() { hosts_field "$1" 2; }
cloud_external_ip() {
    local ip
    ip=$(hosts_field "$1" 4)
    echo "${ip:-$(hosts_field "$1" 2)}"
}
cloud_delete_all() { log "CLOUD=hosts: the VMs are yours; ./reset.sh drops the test database"; }

vm_ssh() {
    local role=$1
    shift
    # shellcheck disable=SC2086
    ssh $SSH_OPTS "$(hosts_field "$role" 3)" "export LC_ALL=C LANG=C; $*"
}
vm_scp() {
    local role=$1
    shift
    # shellcheck disable=SC2086
    scp -q $SSH_OPTS "$@" "$(hosts_field "$role" 3)":
}
