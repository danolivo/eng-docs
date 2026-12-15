#!/bin/bash
# Laptop: the ACE HTTP API of the stand (https://<ctl>:5000, mutual TLS).
#   api.sh                      address, files and a curl example
#   api.sh GET  PATH            for example: api.sh GET /api/v1/tasks/<id>
#   api.sh POST PATH 'JSON'     for example:
#       api.sh POST /api/v1/mtree/diff '{"table": "public.pgbm_move"}'
# The client certificate (CN ace), its key and the CA come from ctl once
# and are kept in SECRETS/api. The API tasks run on ctl next to the ACE loop;
# their result files are in /var/lib/pgbm/api there.
set -euo pipefail
PGBM_HOME=$(cd "$(dirname "$0")" && pwd)
. "$PGBM_HOME/env.sh"
dir=$SECRETS/api
if [ ! -s "$dir/client.key" ]; then
    mkdir -p "$dir"
    chmod 700 "$dir"
    for f in ca.crt client.crt client.key; do
        vm_ssh ctl "sudo cat /etc/pgbm/api/$f" > "$dir/$f"
    done
    chmod 600 "$dir/client.key"
fi
url="https://$(cloud_external_ip ctl):5000"
tls=(--cacert "$dir/ca.crt" --cert "$dir/client.crt" --key "$dir/client.key")
case ${1:-} in
GET)
    curl -sS "${tls[@]}" "$url${2:?path}"
    echo
    ;;
POST)
    body=${3:-'{}'}
    curl -sS "${tls[@]}" -H 'Content-Type: application/json' -d "$body" "$url${2:?path}"
    echo
    ;;
*)
    echo "ACE HTTP API: $url/api/v1 (mutual TLS, client CN ace)"
    echo "files: $dir/ca.crt $dir/client.crt $dir/client.key"
    echo "curl --cacert $dir/ca.crt --cert $dir/client.crt --key $dir/client.key \\"
    echo "     -H 'Content-Type: application/json' -d '{\"table\": \"public.pgbm_move\"}' $url/api/v1/mtree/diff"
    ;;
esac
