#!/bin/bash
# Control VM: write the Prometheus targets from stand.env and restart
# Prometheus. From setup-ctl.sh and refresh-ctl.sh.
set -euo pipefail
. /opt/pgbm/vm/common.sh
{
    echo "global:"
    echo "  scrape_interval: 5s"
    echo "  evaluation_interval: 5s"
    echo "scrape_configs:"
    echo "  - job_name: node"
    echo "    static_configs:"
    for k in $(seq 1 "$PGBM_NODES"); do
        echo "      - targets: ['$(node_ip "$k"):9100']"
        echo "        labels: {node: n$k}"
    done
    echo "      - targets: ['$MY_IP:9100']"
    echo "        labels: {node: ctl}"
    echo "  - job_name: postgres"
    echo "    static_configs:"
    for k in $(seq 1 "$PGBM_NODES"); do
        echo "      - targets: ['$(node_ip "$k"):9187']"
        echo "        labels: {node: n$k}"
    done
} > /etc/prometheus/prometheus.yml
systemctl restart prometheus
