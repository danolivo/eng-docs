# shellcheck shell=bash
# Provider: Google Compute Engine through gcloud. The VM of role R is
# STAND-R, with the label purpose=STAND.

gce_name() { echo "$STAND-$1"; }

cloud_check() {
    gcloud compute instances list --project="$PROJECT" --limit=1 --format='value(name)' > /dev/null \
        || die "gcloud is not authorized: run 'gcloud auth login'"
}

cloud_exists() {
    gcloud compute instances describe "$(gce_name "$1")" --project="$PROJECT" --zone="$ZONE" > /dev/null 2>&1
}

cloud_create() {
    local role=$1 type=$NODE_TYPE disk=$NODE_DISK_GB
    local -a tags=()
    if cloud_exists "$role"; then
        log "$(gce_name "$role") exists"
        return 0
    fi
    if [ "$role" = ctl ]; then
        type=$CTL_TYPE disk=30 tags=(--tags="$STAND-ctl")
    fi
    gcloud compute instances create "$(gce_name "$role")" --project="$PROJECT" --zone="$ZONE" \
        --machine-type="$type" --image-family=debian-12 --image-project=debian-cloud \
        --boot-disk-type=pd-balanced --boot-disk-size="${disk}GB" \
        --labels=purpose="$STAND" ${tags[@]+"${tags[@]}"} --quiet > /dev/null
    log "$(gce_name "$role") created ($type, ${disk} GB)"
}

# The ports of ctl open from outside: 3000 Grafana (password), 5000 the ACE
# HTTP API (client certificate). The rule is for the network tag STAND-ctl.
cloud_open_ports() {
    gcloud compute instances add-tags "$(gce_name ctl)" --project="$PROJECT" --zone="$ZONE" \
        --tags="$STAND-ctl" --quiet > /dev/null
    if ! gcloud compute firewall-rules describe "$STAND-ctl" --project="$PROJECT" > /dev/null 2>&1; then
        gcloud compute firewall-rules create "$STAND-ctl" --project="$PROJECT" \
            --network=default --direction=INGRESS --allow=tcp:3000,tcp:5000 \
            --source-ranges=0.0.0.0/0 --target-tags="$STAND-ctl" --quiet > /dev/null
        log "firewall rule $STAND-ctl created (tcp 3000, 5000)"
    fi
    # the rule of an older version of the stand (Grafana only)
    gcloud compute firewall-rules delete "$STAND-grafana" --project="$PROJECT" --quiet > /dev/null 2>&1 || true
}

cloud_subnet_cidr() {
    gcloud compute networks subnets list --project="$PROJECT" \
        --filter="region:${ZONE%-*} AND network:default" --limit=1 --format='value(ipCidrRange)'
}

cloud_internal_ip() {
    gcloud compute instances describe "$(gce_name "$1")" --project="$PROJECT" --zone="$ZONE" \
        --format='value(networkInterfaces[0].networkIP)'
}

cloud_external_ip() {
    gcloud compute instances describe "$(gce_name "$1")" --project="$PROJECT" --zone="$ZONE" \
        --format='value(networkInterfaces[0].accessConfigs[0].natIP)'
}

cloud_delete_all() {
    local vms
    vms=$(gcloud compute instances list --project="$PROJECT" --filter="labels.purpose=$STAND" --format='value(name)')
    # shellcheck disable=SC2086
    [ -n "$vms" ] && gcloud compute instances delete $vms --project="$PROJECT" --zone="$ZONE" --quiet
    gcloud compute firewall-rules delete "$STAND-ctl" "$STAND-grafana" --project="$PROJECT" --quiet 2> /dev/null
    echo "left:"
    gcloud compute instances list --project="$PROJECT" --filter="labels.purpose=$STAND"
    gcloud compute firewall-rules list --project="$PROJECT" --filter="name~^$STAND-" --format='value(name)'
}

# vm_ssh ROLE 'command'
vm_ssh() {
    local role=$1
    shift
    gcloud compute ssh --project="$PROJECT" --zone="$ZONE" --quiet --verbosity=error "$(gce_name "$role")" \
        --command "export LC_ALL=C LANG=C; $*" \
        2> >(grep -v -E 'setlocale|LC_ALL|perl: warning|LANG|are supported|Falling back|LANGUAGE|Using private SSH key' >&2)
}

# vm_scp ROLE FILE... : copy files to the home directory of the VM
vm_scp() {
    local role=$1
    shift
    gcloud compute scp --project="$PROJECT" --zone="$ZONE" --quiet --verbosity=error "$@" "$(gce_name "$role")":~/
}
