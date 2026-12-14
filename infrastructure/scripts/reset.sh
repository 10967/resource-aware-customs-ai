#!/usr/bin/env bash

# Usage: ./scripts/reset.sh
#
# Resets ai-service between two benchmark runs, without changing the
# deployed configuration: restarts the container only (its limits are kept),
# which clears the Prometheus multiprocess counters and the process memory.
# Then waits for /health and checks the monitoring:
#   MONITORING=local [default] or PROM=<url> set -> every Prometheus target up
#   MONITORING=none (Prometheus on the observer)  -> cAdvisor answers here
# Exits 1 if the API or the monitoring does not answer.
# Ports: API_PORT [8000], PROM_PORT [9090], CADVISOR_PORT [8080].

set -euo pipefail

cd "$(dirname "$0")/.."

export API_PORT="${API_PORT:-8000}"
export PROM_PORT="${PROM_PORT:-9090}"
CADVISOR_PORT="${CADVISOR_PORT:-8080}"
MONITORING="${MONITORING:-local}"
case "$MONITORING" in
    local|none) ;;
    *) echo "MONITORING must be 'local' or 'none' (got '${MONITORING}')" >&2; exit 1 ;;
esac

C=ai-service

CFG=$(docker inspect -f '{{index .Config.Labels "experiment.config"}}' "$C")
echo ">> Resetting ${C} (configuration ${CFG})"

docker restart "$C" > /dev/null

echo ">> Waiting for the API to be healthy..."

# Up = /health answers 200 and, when the API reports a model status (real
# API), the model is loaded again after the restart
api_ready() {
    local body
    body=$(curl -fs --max-time 30 "http://localhost:${API_PORT}/health") || return 1
    case "$body" in
        *'"model_status"'*) [[ "$body" =~ \"model_status\":\ *\"loaded\" ]] ;;
        *) return 0 ;;
    esac
}

for i in $(seq 1 30); do

    if api_ready; then
        echo ">> API is up"
        break
    fi

    if [ "$i" -eq 30 ]; then
        echo "API did not restart on port ${API_PORT}" >&2
        exit 1
    fi

    sleep 2

done

# Counters must start from zero after the restart
COUNT=$(curl -fsL "http://localhost:${API_PORT}/metrics" \
    | grep '^inference_duration_seconds_count' | awk '{print $2}')
echo ">> inference_duration_seconds_count = ${COUNT}"

if [ "$MONITORING" = "local" ] || [ -n "${PROM:-}" ]; then
    ./scripts/check_targets.sh
else
    curl -fs "http://localhost:${CADVISOR_PORT}/healthz" > /dev/null \
        || { echo "cAdvisor does not answer on port ${CADVISOR_PORT}" >&2; exit 1; }
    echo ">> cAdvisor is up on port ${CADVISOR_PORT} (targets are checked on the observer)"
fi

echo ">> ${C} reset (configuration ${CFG})"
