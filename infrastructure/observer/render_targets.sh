#!/usr/bin/env bash

# Usage: ./render_targets.sh
#
# Renders prometheus.yml from prometheus.tmpl.yml for the current session.
# Values are read from .env (copy of .env.example). SERVICE_IP and ARM set in
# the environment take precedence, e.g.:  ARM=vm ./render_targets.sh
#   ARM=container -> scrapes the API (:8000) and cAdvisor (:8080)
#   ARM=vm        -> scrapes the API (:8000), node_exporter (:9100)
#                    and process-exporter (:9256)
# Exits 1 if a value is missing or invalid.

set -euo pipefail

cd "$(dirname "$0")"

# Read KEY=VALUE from .env without executing it
# (ignores comments, surrounding quotes and CRLF line endings)
env_value() {
    [ -f .env ] || return 0
    grep -E "^$1=" .env | tail -n 1 | cut -d= -f2- \
        | sed -e 's/\r$//' -e 's/[[:space:]]#.*$//' -e 's/[[:space:]]*$//' \
              -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'$/\1/" || true
}

SERVICE_IP="${SERVICE_IP:-$(env_value SERVICE_IP)}"
ARM="${ARM:-$(env_value ARM)}"

[ -n "$SERVICE_IP" ] || { echo "SERVICE_IP is not set (.env or environment)" >&2; exit 1; }
[[ "$SERVICE_IP" =~ ^[A-Za-z0-9.-]+$ ]] || { echo "Invalid SERVICE_IP: $SERVICE_IP" >&2; exit 1; }

case "$ARM" in
    container)
        JOBS="  # Container resource metrics (container arm)
  - job_name: cadvisor
    static_configs:
      - targets: [\"${SERVICE_IP}:8080\"]
        labels:
          arm: container"
        ;;
    vm)
        JOBS="  # Guest system metrics (VM arm)
  - job_name: node
    static_configs:
      - targets: [\"${SERVICE_IP}:9100\"]
        labels:
          arm: vm

  # Service process metrics inside the guest (VM arm)
  - job_name: process
    static_configs:
      - targets: [\"${SERVICE_IP}:9256\"]
        labels:
          arm: vm"
        ;;
    *)
        echo "ARM must be 'container' or 'vm' (got '${ARM}')" >&2
        exit 1
        ;;
esac

# Literal replacements ("&" must not refer to the matched text)
shopt -u patsub_replacement 2>/dev/null || true

TEMPLATE=$(cat prometheus.tmpl.yml)
OUT="${TEMPLATE//__SERVICE_IP__/$SERVICE_IP}"
OUT="${OUT//__ARM__/$ARM}"
OUT="${OUT//__ARM_JOBS__/$JOBS}"

if grep -q '__[A-Z_]*__' <<< "$OUT"; then
    echo "Unreplaced placeholder left in the template" >&2
    exit 1
fi

printf '%s\n' "$OUT" > prometheus.yml.tmp
mv prometheus.yml.tmp prometheus.yml

echo "prometheus.yml rendered for ARM=${ARM} at ${SERVICE_IP}"
