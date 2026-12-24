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
#
# SERVICE_IMAGE [mock]:
#   mock -> mock API (infrastructure/Dockerfile)
#   real -> backend api/ + models/model.joblib (infrastructure/Dockerfile.real);
#           the API counts as up only once /health reports the model loaded.
#
# Requires infrastructure/.env (cp .env.example .env): Grafana password.

set -euo pipefail

# Always run from infrastructure/, whatever the caller's directory
cd "$(dirname "$0")/.."

MONITORING="${MONITORING:-local}"
case "$MONITORING" in
    local|none) ;;
    *) echo "MONITORING must be 'local' or 'none' (got '${MONITORING}')" >&2; exit 1 ;;
esac

export SERVICE_IMAGE="${SERVICE_IMAGE:-mock}"
case "$SERVICE_IMAGE" in
    mock|real) ;;
    *) echo "SERVICE_IMAGE must be 'mock' or 'real' (got '${SERVICE_IMAGE}')" >&2; exit 1 ;;
esac

[ -f .env ] || {
    echo "infrastructure/.env is missing: cp .env.example .env, then set GRAFANA_ADMIN_PASSWORD" >&2
    exit 1
}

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

echo ">> Deploying configuration ${CFG^^} (image: ${SERVICE_IMAGE}, monitoring: ${MONITORING})"
echo ">> Ports: API=${API_PORT} Prometheus=${PROM_PORT} Grafana=${GRAFANA_PORT} cAdvisor=${CADVISOR_PORT}"

# .env (Grafana password) + the configuration's limits
COMPOSE=(docker compose --env-file .env --env-file "$ENV_FILE")

# Deploy AI service with selected resources
"${COMPOSE[@]}" up -d --build --force-recreate ai-service

# Start monitoring services
if [ "$MONITORING" = "local" ]; then
    "${COMPOSE[@]}" up -d cadvisor prometheus grafana
else
    "${COMPOSE[@]}" up -d cadvisor
    "${COMPOSE[@]}" stop prometheus grafana
fi

echo ">> Waiting for the API to be healthy..."

# Up = /health answers 200 and, when the API reports a model status (real
# API), the model is loaded
api_ready() {
    local body
    body=$(curl -fs --max-time 30 "http://localhost:${API_PORT}/health") || return 1
    case "$body" in
        *'"model_status"'*) [[ "$body" =~ \"model_status\":\ *\"loaded\" ]] ;;
        *) return 0 ;;
    esac
}

# Wait for API readiness (60 s max)
for i in $(seq 1 30); do

    if api_ready; then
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

echo ">> Configuration ${CFG^^} deployed (image: ${SERVICE_IMAGE}, monitoring: ${MONITORING})"
