# shellcheck shell=bash
# Common settings of every VM. Sourced by the scripts in /opt/pgbm/vm.
# /etc/pgbm/stand.env: static settings from provision.sh.
# /etc/pgbm/self.env:  role (n1.., ctl) and internal address of this VM.
# /etc/pgbm/run.env:   settings of a run from stand.sh / run.sh.
. /etc/pgbm/stand.env
. /etc/pgbm/self.env
[ -f /etc/pgbm/run.env ] && . /etc/pgbm/run.env

PGBM_DB=bench
PGBIN=/usr/lib/postgresql/$PG_MAJOR/bin
VMDIR=/opt/pgbm/vm
LOGDIR=/var/log/pgbm
TEXTFILE_DIR=/var/lib/prometheus/node-exporter
# n1, n2, ... or ctl
SELF=$PGBM_SELF
MY_IP=$PGBM_MY_IP
read -r -a NODE_IPS <<< "$PGBM_NODE_IPS"

# node_ip 2 -> internal IP of n2
node_ip() { echo "${NODE_IPS[$(($1 - 1))]}"; }
# index of this node: n2 -> 2
self_index() { echo "${SELF#n}"; }

# psql as the superuser on this node, through the socket
lpsql() { sudo -u postgres "$PGBIN/psql" -X -v ON_ERROR_STOP=1 -q "$@"; }

log() { echo "== $(date '+%F %T') $*"; }

# helpers for ACE_MODE (mtree or blockmap)
. /opt/pgbm/vm/ace-mode.sh

# write_pg_service FILE: the nodes of the stand for ACE (role ace, password)
write_pg_service() {
    local k
    {
        echo "[$PGBM_STAND]"
        echo "dbname=$PGBM_DB"
        echo "user=ace"
        echo "password=$PGBM_PASSWORD"
        echo "port=5432"
        for k in $(seq 1 "$PGBM_NODES"); do
            echo "[$PGBM_STAND.n$k]"
            echo "host=$(node_ip "$k")"
            echo "dbname=$PGBM_DB"
            echo "user=ace"
            echo "password=$PGBM_PASSWORD"
            echo "port=5432"
        done
    } > "$1"
    chmod 600 "$1"
}
