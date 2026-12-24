#!/usr/bin/env bash

# Usage: ./scripts/memory_check.sh [payload.json]
#
# Memory check of ai-service on configuration C1 (2 GB limit, no swap).
# Deploy first: ./scripts/deploy.sh C1   (SERVICE_IMAGE=mock|real)
#
# Sends a moderate load (CLIENTS [2] sequential clients, no think time) for
# DURATION [60] seconds, samples the container memory from cAdvisor every
# 2 s, and reads the OOM events (cAdvisor container_oom_events_total and the
# cgroup memory.events oom_kill counter).
# Exits 1 if an OOM event occurred, if the maximum working set exceeds 90 % of
# the memory limit, if a request failed, or if a check cannot be done.
#
# Working set (usage minus inactive page cache) is the value compared with the
# limit; usage and the cgroup memory.peak are reported for information.
# payload.json defaults to payloads/mock.json (mock image) or
# payloads/real.validation.json (real image).
#
# This is a validation check, not an experiment: on the mock image the output
# is labelled MOCK and must never be reported as a result.

set -euo pipefail


SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
INFRA_DIR=$(dirname "$SCRIPT_DIR")

C=ai-service
API="http://localhost:${API_PORT:-8000}"
CADVISOR="http://localhost:${CADVISOR_PORT:-8080}"
DURATION="${DURATION:-60}"
CLIENTS="${CLIENTS:-2}"
REQUIRED_CONFIG=C1
THRESHOLD_PCT=90

fail() { echo "MEMORY CHECK FAILED: $*" >&2; exit 1; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"; jobs -p | xargs -r kill 2>/dev/null || true' EXIT

# --- Preconditions -------------------------------------------------------------------
[ "$(docker inspect -f '{{.State.Running}}' "$C" 2>/dev/null)" = "true" ] \
    || fail "${C} is not running: ./scripts/deploy.sh ${REQUIRED_CONFIG}"

CFG=$(docker inspect -f '{{index .Config.Labels "experiment.config"}}' "$C")
[ "$CFG" = "$REQUIRED_CONFIG" ] \
    || fail "${C} runs configuration '${CFG}', this check needs ${REQUIRED_CONFIG}: ./scripts/deploy.sh ${REQUIRED_CONFIG}"

IMAGE_KIND=$(docker inspect -f '{{index .Config.Labels "experiment.image"}}' "$C")
case "$IMAGE_KIND" in
    mock) TAG="[MOCK]"; DEFAULT_PAYLOAD="$INFRA_DIR/payloads/mock.json" ;;
    real) TAG="[real API - validation test]"; DEFAULT_PAYLOAD="$INFRA_DIR/payloads/real.validation.json" ;;
    *)    fail "label experiment.image is '${IMAGE_KIND}' (expected mock or real): redeploy with ./scripts/deploy.sh ${REQUIRED_CONFIG}" ;;
esac
PAYLOAD="${1:-$DEFAULT_PAYLOAD}"
[ -f "$PAYLOAD" ] || fail "payload file not found: ${PAYLOAD}"

LIMIT=$(docker inspect -f '{{.HostConfig.Memory}}' "$C")
[ "$LIMIT" -eq $((2 * 1024 * 1024 * 1024)) ] \
    || fail "memory limit is ${LIMIT} bytes, C1 expects 2147483648 (./scripts/verify_limits.sh)"
THRESHOLD=$((LIMIT * THRESHOLD_PCT / 100))

curl -fs --max-time 10 "${CADVISOR}/healthz" > /dev/null || fail "cAdvisor does not answer on ${CADVISOR}"

# One cAdvisor metric for ai-service (value field; 0 if absent)
cadvisor_metric() {
    awk -v m="$1" '
        index($0, m "{") == 1 && index($0, "name=\"ai-service\"") {
            sub(/^[^}]*} /, ""); if ($1 + 0 > v) v = $1 + 0; found = 1 }
        END { printf "%.0f\n", found ? v : 0 }' "$2"
}

scrape() { curl -fs --max-time 10 "${CADVISOR}/metrics" > "$1"; }

# cgroup v2 counter of the container (memory.events or memory.peak)
cgroup_value() {
    # MSYS_NO_PATHCONV: Git Bash must not rewrite the /sys path
    MSYS_NO_PATHCONV=1 docker exec "$C" cat "/sys/fs/cgroup/$1" 2>/dev/null | awk -v k="$2" 'k == "" || $1 == k { print $NF; exit }'
}

# Wait until cAdvisor reports the container (it may have just been recreated)
for i in $(seq 1 15); do
    scrape "$TMP/m"
    [ "$(cadvisor_metric container_memory_working_set_bytes "$TMP/m")" -gt 0 ] && break
    [ "$i" -eq 15 ] && fail "cAdvisor reports no memory series for ${C}"
    sleep 2
done

OOM_CADV_BEFORE=$(cadvisor_metric container_oom_events_total "$TMP/m")
OOM_CG_BEFORE=$(cgroup_value memory.events oom_kill)
[ -n "$OOM_CG_BEFORE" ] || fail "cannot read memory.events in ${C}"

# Warm-up request: the real API loads its model lazily
code=$(curl -s -o "$TMP/first" -w '%{http_code}' --max-time 60 \
    -H 'Content-Type: application/json' --data-binary @- "${API}/predict" < "$PAYLOAD") || code=000
[ "$code" = "200" ] || fail "/predict returned HTTP ${code} before the load: $(head -c 300 "$TMP/first" 2>/dev/null)"

echo "================================================================"
echo " ${TAG} memory check - ${C}, configuration ${CFG}, image ${IMAGE_KIND}"
echo " Limit ${LIMIT} bytes, threshold ${THRESHOLD_PCT} % = ${THRESHOLD} bytes"
echo " Load: ${CLIENTS} clients x ${DURATION} s, payload $(basename "$PAYLOAD")"
echo "================================================================"

# --- Load -------------------------------------------------------------------------------
END=$(( $(date +%s) + DURATION ))

client() {
    local n=0 err=0 code
    while [ "$(date +%s)" -lt "$END" ]; do
        code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 60 \
            -H 'Content-Type: application/json' --data-binary @- "${API}/predict" < "$PAYLOAD") || code=000
        if [ "$code" = "200" ]; then n=$((n + 1)); else err=$((err + 1)); fi
    done
    echo "$n $err" > "$TMP/client.$1"
}

for k in $(seq 1 "$CLIENTS"); do client "$k" & done

# --- Sampling ---------------------------------------------------------------------------
MAX_WS=0
MAX_USAGE=0
SAMPLES=0
while [ "$(date +%s)" -lt "$END" ]; do
    if scrape "$TMP/m"; then
        ws=$(cadvisor_metric container_memory_working_set_bytes "$TMP/m")
        usage=$(cadvisor_metric container_memory_usage_bytes "$TMP/m")
        [ "$ws" -gt "$MAX_WS" ] && MAX_WS=$ws
        [ "$usage" -gt "$MAX_USAGE" ] && MAX_USAGE=$usage
        SAMPLES=$((SAMPLES + 1))
        printf "  %s t+%3ss working_set=%6.1f MB usage=%6.1f MB\n" "$TAG" \
            "$((DURATION - END + $(date +%s)))" "$(awk "BEGIN{print $ws/1048576}")" "$(awk "BEGIN{print $usage/1048576}")"
    fi
    sleep 2
done
wait

scrape "$TMP/m" || fail "cannot read cAdvisor after the load"
OOM_CADV_AFTER=$(cadvisor_metric container_oom_events_total "$TMP/m")
OOM_CG_AFTER=$(cgroup_value memory.events oom_kill)
PEAK=$(cgroup_value memory.peak "")
RUNNING=$(docker inspect -f '{{.State.Running}}' "$C")
OOMKILLED=$(docker inspect -f '{{.State.OOMKilled}}' "$C")

OK_REQ=0; ERR_REQ=0
for f in "$TMP"/client.*; do
    read -r n e < "$f"; OK_REQ=$((OK_REQ + n)); ERR_REQ=$((ERR_REQ + e))
done

mb() { awk "BEGIN { printf \"%.1f\", $1 / 1048576 }"; }
pct() { awk "BEGIN { printf \"%.1f\", 100 * $1 / $LIMIT }"; }

echo "----------------------------------------------------------------"
echo " ${TAG} requests          : ${OK_REQ} x 200, ${ERR_REQ} errors"
echo " ${TAG} samples           : ${SAMPLES} (cAdvisor, every 2 s)"
echo " ${TAG} max working set   : ${MAX_WS} bytes ($(mb "$MAX_WS") MB, $(pct "$MAX_WS") % of limit)"
echo " ${TAG} max usage         : ${MAX_USAGE} bytes ($(mb "$MAX_USAGE") MB, $(pct "$MAX_USAGE") % of limit)"
echo " ${TAG} cgroup memory.peak: ${PEAK:-n/a} bytes${PEAK:+ ($(mb "$PEAK") MB, since container start)}"
echo " ${TAG} OOM events        : cAdvisor ${OOM_CADV_BEFORE} -> ${OOM_CADV_AFTER}, cgroup oom_kill ${OOM_CG_BEFORE} -> ${OOM_CG_AFTER}, OOMKilled=${OOMKILLED}"
echo "----------------------------------------------------------------"

[ "$RUNNING" = "true" ] || fail "${C} is no longer running"
if [ "$OOMKILLED" != "false" ] || [ "$OOM_CADV_AFTER" -ne "$OOM_CADV_BEFORE" ] \
    || [ "$OOM_CG_AFTER" -ne "$OOM_CG_BEFORE" ]; then
    fail "OOM event during the load"
fi
[ "$ERR_REQ" -eq 0 ] || fail "${ERR_REQ} requests failed during the load"
[ "$SAMPLES" -gt 0 ] || fail "no cAdvisor sample during the load"
[ "$MAX_WS" -le "$THRESHOLD" ] \
    || fail "max working set ${MAX_WS} bytes exceeds ${THRESHOLD_PCT} % of the limit (${THRESHOLD} bytes)"

echo ">> ${TAG} memory OK: no OOM, max working set $(pct "$MAX_WS") % of the ${CFG} limit"
if [ "$IMAGE_KIND" = "mock" ]; then
    echo ">> MOCK image: this validates the tooling only, never an experiment result"
else
    echo ">> Real API: validation test on this PC, not an experiment result"
fi
