#!/usr/bin/env bash

# Usage:
# ./scripts/collect_stats.sh <output.csv> [interval_seconds]

set -euo pipefail

OUT="${1:?output csv required}"
INTERVAL="${2:-1}"

echo "timestamp,container,cpu_percent,mem_usage,mem_percent" > "$OUT"

while true; do

    TS=$(date +%s)

    docker stats --no-stream \
        --format "{{.Name}},{{.CPUPerc}},{{.MemUsage}},{{.MemPerc}}" ai-service \
        | sed "s/^/${TS},/" >> "$OUT"

    sleep "$INTERVAL"

done
