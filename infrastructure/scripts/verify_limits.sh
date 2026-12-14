#!/usr/bin/env bash

# Usage: ./scripts/verify_limits.sh [C1|C2|C3|C4]
#
# Compares the effective limits of the ai-service container (docker inspect)
# with the values of configs/<config>.env. Exits 1 if any value differs.
# Without argument, the config is read from the container's
# "experiment.config" label.

set -euo pipefail

cd "$(dirname "$0")/.."

C=ai-service

# Configuration actually deployed (label set by docker-compose.yml)
DEPLOYED=$(docker inspect -f '{{index .Config.Labels "experiment.config"}}' "$C")

CFG=$(echo "${1:-$DEPLOYED}" | tr '[:upper:]' '[:lower:]')
ENV_FILE="configs/${CFG}.env"

[ -f "$ENV_FILE" ] || {
    echo "Unknown config: $CFG" >&2
    exit 1
}

# Read one key from the env file (tolerates CRLF line endings)
get_env() {
    grep -E "^$1=" "$ENV_FILE" | tail -n 1 | cut -d= -f2- | tr -d '\r'
}

# Convert a Docker size (2g, 512m, 64k, or bytes) to bytes
to_bytes() {
    local v="${1,,}"
    local n="${v%[kmg]}"
    case "$v" in
        *g) echo $((n * 1024 * 1024 * 1024)) ;;
        *m) echo $((n * 1024 * 1024)) ;;
        *k) echo $((n * 1024)) ;;
        *)  echo "$n" ;;
    esac
}

# Expected values, from the configuration file
EXP_CFG=$(get_env CONFIG_NAME)
EXP_NANO=$(awk -v c="$(get_env CPU_LIMIT)" 'BEGIN { printf "%.0f", c * 1e9 }')
EXP_MEM=$(to_bytes "$(get_env MEM_LIMIT)")
EXP_SWAP="$EXP_MEM"   # memswap_limit = mem_limit: no swap allowed
EXP_SET=$(get_env CPUSET)

# Actual values, from Docker
NANO=$(docker inspect -f '{{.HostConfig.NanoCpus}}' "$C")
MEM=$(docker inspect -f '{{.HostConfig.Memory}}' "$C")
SWAP=$(docker inspect -f '{{.HostConfig.MemorySwap}}' "$C")
SET=$(docker inspect -f '{{.HostConfig.CpusetCpus}}' "$C")

FAIL=0

check() {
    local name="$1" expected="$2" actual="$3" status="OK"
    if [ "$expected" != "$actual" ]; then
        status="MISMATCH"
        FAIL=1
    fi
    printf "%-14s expected=%-12s actual=%-12s %s\n" "$name" "$expected" "$actual" "$status"
}

echo "================================================================"
echo " Configuration : ${CFG^^} (deployed label: ${DEPLOYED})"
echo "================================================================"

check "Config label" "$EXP_CFG" "$DEPLOYED"
check "NanoCpus" "$EXP_NANO" "$NANO"
check "Memory" "$EXP_MEM" "$MEM"
check "MemorySwap" "$EXP_SWAP" "$SWAP"
check "CpusetCpus" "$EXP_SET" "$SET"

echo "----------------------------------------------------------------"
echo " CPU limit   : $(awk "BEGIN {print $NANO/1e9}") vCPU on cpuset $SET"
echo " Memory      : $(awk "BEGIN {print $MEM/1024/1024/1024}") GB (swap+mem: $(awk "BEGIN {print $SWAP/1024/1024/1024}") GB)"
echo "================================================================"

if [ "$FAIL" -ne 0 ]; then
    echo "ERROR: effective limits do not match $ENV_FILE" >&2
    exit 1
fi

echo ">> Limits match $ENV_FILE"
