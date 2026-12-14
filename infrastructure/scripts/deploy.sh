#!/usr/bin/env bash

# Usage: ./scripts/deploy.sh C1|C2|C3|C4
#
# Published ports can be overridden from the shell (defaults in brackets):
#   API_PORT [8000]  PROM_PORT [9090]  GRAFANA_PORT [3000]  CADVISOR_PORT [8080]
# Example: PROM_PORT=19090 ./scripts/deploy.sh C3
#
# MONITORING [local]:
#   local -> ai-service + cAdvisor + Prometheus + Grafana on this PC
#   none  -> ai-service + cAdvisor only (Prometheus/Grafana run on the observer;
#            local ones are stopped). Set PROM=<observer url> to also check
#            the observer's targets from here.

set -euo pipefail

# Always run from infrastructure/, whatever the caller's directory
cd "$(dirname "$0")/.."

MONITORING="${MONITORING:-local}"
case "$MONITORING" in
    local|none) ;;
    *) echo "MONITORING must be 'local' or 'none' (got '${MONITORING}')" >&2; exit 1 ;;
esac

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

echo ">> Deploying configuration ${CFG^^} (monitoring: ${MONITORING})"
echo ">> Ports: API=${API_PORT} Prometheus=${PROM_PORT} Grafana=${GRAFANA_PORT} cAdvisor=${CADVISOR_PORT}"

# Deploy AI service with selected resources
docker compose --env-file "$ENV_FILE" up -d --build --force-recreate ai-service

# Start monitoring services
if [ "$MONITORING" = "local" ]; then
    docker compose --env-file "$ENV_FILE" up -d cadvisor prometheus grafana
else
    docker compose --env-file "$ENV_FILE" up -d cadvisor
    docker compose --env-file "$ENV_FILE" stop prometheus grafana
fi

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

# Verify the monitoring
if [ "$MONITORING" = "local" ] || [ -n "${PROM:-}" ]; then
    # Prometheus answers and scrapes every target
    ./scripts/check_targets.sh
else
    # Prometheus runs on the observer: check that cAdvisor answers here
    for i in $(seq 1 30); do
        curl -fs "http://localhost:${CADVISOR_PORT}/healthz" > /dev/null && break
        if [ "$i" -eq 30 ]; then
            echo "cAdvisor did not start on port ${CADVISOR_PORT}" >&2
            exit 1
        fi
        sleep 2
    done
    echo ">> cAdvisor is up on port ${CADVISOR_PORT}"
    echo ">> On the observer: PROM=http://localhost:9090 ./scripts/check_targets.sh"
fi

echo ">> Configuration ${CFG^^} deployed (monitoring: ${MONITORING})"
