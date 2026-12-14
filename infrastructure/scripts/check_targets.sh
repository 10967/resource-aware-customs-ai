#!/usr/bin/env bash

# Usage: ./scripts/check_targets.sh [timeout_seconds]
#
# Waits until every Prometheus scrape target is "up".
# Exits 1 if Prometheus does not answer, has no target, or if a target is
# still not "up" when the timeout (default 60 s) expires.
# Prometheus address: PROM=<url> (e.g. PROM=http://localhost:9090 on the
# observer), otherwise http://localhost:${PROM_PORT} with PROM_PORT [9090].

set -euo pipefail

PROM="${PROM:-http://localhost:${PROM_PORT:-9090}}"
PROM="${PROM%/}"
TIMEOUT="${1:-60}"
URL="${PROM}/api/v1/targets?state=active"

echo ">> Checking Prometheus targets (${URL}, timeout ${TIMEOUT}s)..."

DEADLINE=$((SECONDS + TIMEOUT))
LAST=""

# Print each line of stdin indented
indent() {
    while IFS= read -r line; do
        printf '   %s\n' "$line"
    done
}

while true; do

    if JSON=$(curl -fsS --max-time 5 "$URL" 2>/dev/null); then

        # One "<job> <health>" line per target (no jq/python dependency).
        # "|| true": a just-started Prometheus returns an empty target list,
        # grep then exits 1 and set -e would kill the script without a message.
        LAST=$(echo "$JSON" \
            | grep -o '"scrapePool":"[^"]*"\|"health":"[^"]*"' \
            | cut -d'"' -f4 \
            | paste -d' ' - - || true)

        TOTAL=$(echo "$LAST" | grep -c . || true)
        UP=$(echo "$LAST" | grep -c ' up$' || true)

        if [ "$TOTAL" -gt 0 ] && [ "$UP" -eq "$TOTAL" ]; then
            indent <<< "$LAST"
            echo ">> All ${TOTAL} Prometheus targets are up"
            exit 0
        fi
    else
        LAST="Prometheus does not respond at ${PROM}"
    fi

    if [ "$SECONDS" -ge "$DEADLINE" ]; then
        echo "ERROR: Prometheus targets not all up after ${TIMEOUT}s:" >&2
        indent <<< "${LAST:-no target}" >&2
        exit 1
    fi

    sleep 2

done
