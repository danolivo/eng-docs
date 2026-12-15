#!/bin/bash
# Control VM: the ACE HTTP API (ace server) as the unit pgbm-ace-api, with
# mutual TLS. Makes once a CA, a client certificate with CN ace (the role
# that API tasks use with SET ROLE) and a server certificate whose names are
# the external and the internal address of ctl (made again when the external
# address changes). Writes its own ace.yaml and pg_service.conf in
# /var/lib/pgbm/api and (re)starts the unit. Root; from setup-ctl.sh,
# refresh-ctl.sh and ace-update.sh. Idempotent.
set -euo pipefail
. /opt/pgbm/vm/common.sh
PKI=/etc/pgbm/api
W=/var/lib/pgbm/api
mkdir -p "$PKI" "$W"
chmod 700 "$PKI"
cd "$PKI"

if [ ! -s ca.crt ]; then
    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=$PGBM_STAND ACE API CA" \
        -keyout ca.key -out ca.crt 2> /dev/null
    openssl req -newkey rsa:2048 -nodes -subj "/CN=ace" -keyout client.key -out client.csr 2> /dev/null
    openssl x509 -req -in client.csr -CA ca.crt -CAkey ca.key -CAcreateserial -days 3650 \
        -extfile <(printf 'extendedKeyUsage=clientAuth\n') -out client.crt 2> /dev/null
    rm -f client.csr
    log "ACE API: CA and client certificate (CN ace) made"
fi
san="IP:$MY_IP,DNS:localhost,IP:127.0.0.1"
[ -n "${PGBM_CTL_EXTERNAL_IP:-}" ] && san="IP:$PGBM_CTL_EXTERNAL_IP,$san"
if [ ! -s server.crt ] || [ "$(cat server.san 2> /dev/null)" != "$san" ]; then
    openssl req -newkey rsa:2048 -nodes -subj "/CN=$PGBM_STAND-ctl" -keyout server.key -out server.csr 2> /dev/null
    openssl x509 -req -in server.csr -CA ca.crt -CAkey ca.key -CAcreateserial -days 3650 \
        -extfile <(printf 'subjectAltName=%s\nextendedKeyUsage=serverAuth\n' "$san") -out server.crt 2> /dev/null
    rm -f server.csr
    echo "$san" > server.san
    log "ACE API: server certificate for $san"
fi
chmod 600 ./*.key

# ace.yaml of the installed ACE, with the server part
cd "$W"
/usr/local/bin/ace config init --path ace.yaml --force > /dev/null
awk -v mc="${ACE_MAX_CONN:-4}" -v cl="$PGBM_STAND" -v ks="${KEEP_SEQSCAN:-false}" -v pki="$PKI" -v w="$W" '
    /^[A-Za-z_]+:/ { top = $1 }
    /^default_cluster:/ { print "default_cluster: \"" cl "\""; next }
    top == "postgres:" && /^  keep_server_seqscan:/ { print "  keep_server_seqscan: " ks; next }
    top == "mtree:" && /^  max_connections:/ { print "  max_connections: " mc; next }
    top == "server:" && /^  listen_address:/ { print "  listen_address: \"0.0.0.0\""; next }
    top == "server:" && /^  listen_port:/ { print "  listen_port: 5000"; next }
    top == "server:" && /^  tls_cert_file:/ { print "  tls_cert_file: \"" pki "/server.crt\""; next }
    top == "server:" && /^  tls_key_file:/ { print "  tls_key_file: \"" pki "/server.key\""; next }
    top == "server:" && /^  allowed_common_names:/ { print "  allowed_common_names: [\"ace\"]"; next }
    top == "server:" && /^  taskstore_path:/ { print "  taskstore_path: \"" w "/tasks.db\""; next }
    top == "cert_auth:" && /^  ca_cert_file:/ { print "  ca_cert_file: \"" pki "/ca.crt\""; next }
    { print }' ace.yaml > ace.yaml.tmp && mv ace.yaml.tmp ace.yaml
write_pg_service "$W/pg_service.conf"

cat > /etc/systemd/system/pgbm-ace-api.service <<UNIT
[Unit]
Description=ACE HTTP API (mutual TLS) on port 5000
After=network-online.target
[Service]
ExecStart=/usr/local/bin/ace server
WorkingDirectory=$W
Environment=ACE_CONFIG=$W/ace.yaml ACE_PGSERVICEFILE=$W/pg_service.conf
Restart=on-failure
RestartSec=5
StandardOutput=append:$LOGDIR/ace-api.log
StandardError=append:$LOGDIR/ace-api.log
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable -q pgbm-ace-api
systemctl restart pgbm-ace-api
sleep 2
systemctl is-active -q pgbm-ace-api && log "ACE API: running on port 5000" || { log "ACE API: not running, see $LOGDIR/ace-api.log"; tail -n 5 "$LOGDIR/ace-api.log"; exit 1; }
