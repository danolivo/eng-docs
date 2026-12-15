# shellcheck shell=bash
# Settings of the stand (laptop side). Every value can be set in the
# environment before a script runs, for example: SCALE=50 ./stand.sh
# A script sets PGBM_HOME (its directory) and then sources this file.
#
#   CLOUD            gce: the scripts create and delete GCE VMs;
#                    hosts: VMs of any cloud that you made yourself, listed
#                    in HOSTS_FILE (see hosts.conf.example)
#   PROJECT, ZONE    GCE project and zone (CLOUD=gce)
#   STAND            name prefix and label of the VMs, ACE cluster name; give
#                    every stand of one project its own name
#   NODES            number of database nodes (CLOUD=hosts: from HOSTS_FILE)
#   NODE_TYPE        machine type of a database node (CLOUD=gce)
#   CTL_TYPE         machine type of the control VM: ACE, Prometheus, Grafana
#   NODE_DISK_GB     disk of a node, pd-balanced (CLOUD=gce)
#   PG_MAJOR         PostgreSQL major version (PGDG packages)
#   SLOT_WAL_KEEP    max_slot_wal_keep_size of a node: a slot that nobody
#                    reads cannot fill the disk
#   SCALE            pgbench scale factor; must be >= NODES
#   CLIENTS          pgbench clients on each node
#   RATE             pgbench transactions per second on each node (-R);
#                    0 = no limit. The limit keeps logical replication and
#                    mtree listen ahead of the backends: the slot of a node
#                    gets NODES x RATE commits per second, and listen of ACE
#                    main applies about 170 per second (README.md)
#   DURATION         pgbench run time in seconds
#   ACE_SRC          ACE source tree; provision.sh builds the binary here
#   ACE_BIN          ready ACE binary for linux/amd64 (skips the build)
#   ACE_START_DELAY  seconds between the start of the load and ACE
#   DIFF_INTERVAL    seconds between the starts of two diff rounds
#   RERUN_DELAY      seconds before table-rerun of a diff that found rows;
#                    0 = no rerun
#   ACE_MAX_CONN     mtree.max_connections in ace.yaml (at least 3)
#   PAIR_WEIGHT      percent of pgbench transactions that change pgbm_pair
#                    (two-column key); 0 = none
#   BLOCK_SIZE       rows per leaf for mtree build (-b); empty = ACE default;
#                    below 1000 adds --override-block-size. 10 gives 100k
#                    leaves for pgbench_accounts at SCALE=10. With
#                    ACE_MODE=blockmap: --block-size of blockmap build
#   KEEP_SEQSCAN     postgres.keep_server_seqscan of ACE: false (ACE sends
#                    enable_seqscan = off) or true (server setting)
#   TREE_ANALYZE     after mtree build: auto (autovacuum decides), now
#                    (ANALYZE every tree table) or never (autovacuum
#                    vacuums the tree tables but does not ANALYZE them)
#   ACE_MODE         mtree: the ACE loop builds Merkle trees, runs mtree
#                    listen and mtree table-diff; blockmap: block lists,
#                    blockmap listen and table-diff (which uses the block
#                    lists); the final check compares with a full table-diff
#   LISTEN           1 = the ACE loop runs listen; 0 = no listen, every
#                    table-diff reads the slot itself (blockmap) or drains
#                    the CDC itself (mtree)
#   LISTEN_ARGS      more arguments of blockmap listen, for example
#                    "--rehash-interval 2s --rehash-batch 5000" (commas
#                    work as spaces: --rehash-interval=2s,--rehash-batch=5000)
#   BLOCKS_SAMPLE    seconds between two counts of the dirty blocks of every
#                    block list (ACE_MODE=blockmap; blocks.csv on ctl)
#   NO_USER_STATS    1 = stand.sh makes the user tables without statistics
#                    and with autovacuum off
#   SECRETS          local copy of the passwords of the stand
#   BG               1 = a laptop script goes to the background, writes
#                    logs/<script>.log and returns at once; ./wait.sh <script>
CLOUD=${CLOUD:-gce}
PROJECT=${PROJECT:-andrei-dev}
ZONE=${ZONE:-us-east1-b}
STAND=${STAND:-pgbm}
NODES=${NODES:-2}
NODE_TYPE=${NODE_TYPE:-e2-standard-2}
CTL_TYPE=${CTL_TYPE:-e2-standard-2}
NODE_DISK_GB=${NODE_DISK_GB:-100}
PG_MAJOR=${PG_MAJOR:-18}
SLOT_WAL_KEEP=${SLOT_WAL_KEEP:-20GB}
SCALE=${SCALE:-10}
CLIENTS=${CLIENTS:-4}
RATE=${RATE:-50}
DURATION=${DURATION:-86400}
ACE_SRC=${ACE_SRC:-$HOME/pgedge/ace}
ACE_BIN=${ACE_BIN:-}
ACE_START_DELAY=${ACE_START_DELAY:-10}
DIFF_INTERVAL=${DIFF_INTERVAL:-60}
RERUN_DELAY=${RERUN_DELAY:-20}
ACE_MAX_CONN=${ACE_MAX_CONN:-4}
PAIR_WEIGHT=${PAIR_WEIGHT:-10}
BLOCK_SIZE=${BLOCK_SIZE:-}
KEEP_SEQSCAN=${KEEP_SEQSCAN:-false}
TREE_ANALYZE=${TREE_ANALYZE:-auto}
NO_USER_STATS=${NO_USER_STATS:-0}
ACE_MODE=${ACE_MODE:-mtree}
LISTEN=${LISTEN:-1}
LISTEN_ARGS=${LISTEN_ARGS:-}
BLOCKS_SAMPLE=${BLOCKS_SAMPLE:-15}
SECRETS=${SECRETS:-$HOME/.config/pgbm-$STAND}
HOSTS_FILE=${HOSTS_FILE:-$PGBM_HOME/hosts.conf}

log() { echo "== $(date +%H:%M:%S) $*"; }
die() { echo "ERROR: $*" >&2; exit 1; }

# The provider: cloud_check, cloud_open_ports, cloud_create ROLE,
# cloud_exists ROLE, cloud_internal_ip ROLE, cloud_external_ip ROLE,
# cloud_subnet_cidr, cloud_delete_all, vm_ssh ROLE CMD, vm_scp ROLE FILE...
# A role is n1..nN or ctl.
[ -f "$PGBM_HOME/cloud/$CLOUD.sh" ] || die "unknown CLOUD=$CLOUD (see cloud/)"
# shellcheck source=cloud/gce.sh
. "$PGBM_HOME/cloud/$CLOUD.sh"

node_roles() {
    local n
    for n in $(seq 1 "$NODES"); do echo "n$n"; done
}
all_roles() {
    node_roles
    echo ctl
}
# run a command on every node at the same time, wait for all
vm_ssh_nodes() {
    local r p rc=0
    local pids=""
    for r in $(node_roles); do
        (set -o pipefail; vm_ssh "$r" "$*" 2>&1 | sed "s/^/[$r] /") &
        pids="$pids $!"
    done
    for p in $pids; do wait "$p" || rc=1; done
    return $rc
}

# settings of a run, written to /etc/pgbm/run.env on every VM
run_env() {
    cat <<ENV
SCALE=$SCALE
CLIENTS=$CLIENTS
RATE=$RATE
DURATION=$DURATION
ACE_START_DELAY=$ACE_START_DELAY
DIFF_INTERVAL=$DIFF_INTERVAL
RERUN_DELAY=$RERUN_DELAY
ACE_MAX_CONN=$ACE_MAX_CONN
PAIR_WEIGHT=$PAIR_WEIGHT
BLOCK_SIZE=$BLOCK_SIZE
KEEP_SEQSCAN=$KEEP_SEQSCAN
TREE_ANALYZE=$TREE_ANALYZE
NO_USER_STATS=$NO_USER_STATS
ACE_MODE=$ACE_MODE
LISTEN=$LISTEN
LISTEN_ARGS="$LISTEN_ARGS"
BLOCKS_SAMPLE=$BLOCKS_SAMPLE
ENV
}
push_run_env() {
    local r env
    env=$(run_env)
    for r in $(all_roles); do
        vm_ssh "$r" "echo '$env' | sudo tee /etc/pgbm/run.env > /dev/null"
    done
}

# job NAME "$@": the start of every laptop script. With BG=1 the script
# starts itself again in the background with its output in logs/NAME.log
# and returns. The last line of the output is NAME-OK or NAME-FAILED.
job() {
    local name=$1
    shift
    JOB_NAME=$(echo "$name" | tr '[:lower:]' '[:upper:]')
    if [ -n "${BG:-}" ] && [ -z "${PGBM_IN_BG:-}" ]; then
        mkdir -p "$PGBM_HOME/logs"
        PGBM_IN_BG=1 nohup "$0" "$@" > "$PGBM_HOME/logs/$name.log" 2>&1 < /dev/null &
        echo "$name started in the background: logs/$name.log; ./wait.sh $name"
        exit 0
    fi
    trap 'rc=$?; [ $rc -eq 0 ] && echo "$JOB_NAME-OK" || echo "$JOB_NAME-FAILED (exit $rc)"' EXIT
}
