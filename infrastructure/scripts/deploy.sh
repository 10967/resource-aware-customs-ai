#!/usr/bin/env bash

# Usage: ./scripts/deploy.sh C1|C2|C3|C4
#
# Published ports can be overridden from the shell (defaults in brackets):
#   API_PORT [8000]  PROM_PORT [9090]  GRAFANA_PORT [3000]  CADVISOR_PORT [8080]
# Example: PROM_PORT=19090 ./scripts/deploy.sh C3

set -euo pipefail

# Always run from infrastructure/, whatever the caller's directory
cd "$(dirname "$0")/.."

# Ports read by docker-compose.yml and by the checks below
export API_PORT="${API_PORT:-8000}"
export PROM_PORT="${PROM_PORT:-9090}"
export GRAFANA_PORT="${GRAFANA_PORT:-3000}"
export CADVISOR_PORT="${CADVISOR_PORT:-8080}"

# Convert configuration name to lowercase
CFG=$(echo "${1:?usage: deploy.sh C1|C2|C3|C4}" | tr '[:upper:]' '[:lower:]')

# Select environment file
ENV_FILE="configs/${CFG}.env"

# Verify configuration exists
[ -f "$ENV_FILE" ] || {
    echo "Unknown config: $1" >&2
    exit 1
}

echo ">> Deploying configuration ${CFG^^}"
echo ">> Ports: API=${API_PORT} Prometheus=${PROM_PORT} Grafana=${GRAFANA_PORT} cAdvisor=${CADVISOR_PORT}"

# Deploy AI service with selected resources
docker compose --env-file "$ENV_FILE" up -d --build --force-recreate ai-service

# Start monitoring services
docker compose --env-file "$ENV_FILE" up -d cadvisor prometheus grafana

echo ">> Waiting for the API to be healthy..."

# Wait for API readiness (60 s max)
for i in $(seq 1 30); do

    if curl -fs "http://localhost:${API_PORT}/health" > /dev/null; then
        echo ">> API is up"
        break
    fi

    if [ "$i" -eq 30 ]; then
        echo "API did not start on port ${API_PORT}" >&2
        exit 1
    fi

    sleep 2

done

# Verify effective resource limits against the configuration file
./scripts/verify_limits.sh "$CFG"

# Verify that Prometheus answers and scrapes every target
./scripts/check_targets.sh

echo ">> Configuration ${CFG^^} deployed and monitored"
