#!/usr/bin/env bash

# Usage: ./scripts/reset.sh
#
# Resets ai-service between two benchmark runs, without changing the
# deployed configuration: restarts the container only (its limits are kept),
# which clears the Prometheus multiprocess counters and the process memory.
# Then waits for /health and checks that every Prometheus target is up.
# Exits 1 if the API or Prometheus does not answer.
# Ports: API_PORT [8000], PROM_PORT [9090].

set -euo pipefail

cd "$(dirname "$0")/.."

export API_PORT="${API_PORT:-8000}"
export PROM_PORT="${PROM_PORT:-9090}"

C=ai-service

CFG=$(docker inspect -f '{{index .Config.Labels "experiment.config"}}' "$C")
echo ">> Resetting ${C} (configuration ${CFG})"

docker restart "$C" > /dev/null

echo ">> Waiting for the API to be healthy..."

for i in $(seq 1 30); do

    if curl -fs "http://localhost:${API_PORT}/health" > /dev/null; then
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

./scripts/check_targets.sh

echo ">> ${C} reset (configuration ${CFG})"
