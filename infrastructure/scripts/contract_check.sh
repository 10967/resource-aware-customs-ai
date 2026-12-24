#!/usr/bin/env bash

# Usage: ./scripts/contract_check.sh <api-url> [payload.json]
#
# Checks that an API (mock or real) fulfils the contract the infrastructure
# relies on. Stops with exit code 1 and a message at the first deviation.
#   1. (optional) MODEL_FILE=<path>: the file is the real model, not a Git LFS
#      pointer, and its SHA-256 equals the one recorded in docs/versions.md
#   2. GET /health = 200 (and, if the API reports a model status, "loaded")
#   3. GET /metrics answers 200 (redirects followed) and exposes
#      inference_duration_seconds
#   4. POST /predict with the payload = 200 with risk_class, risk_probability
#      and inference_time_ms
#   5. REQUESTS [200] concurrent /predict requests: all 200, and the
#      inference_duration_seconds_count read on /metrics grows by exactly
#      REQUESTS on every one of SCRAPES [10] scrapes, i.e. the counter is
#      aggregated over all Uvicorn workers (Prometheus multiprocess mode)
#
# payload.json defaults to payloads/mock.json. For the real API use
# payloads/real.validation.json.
#
# Examples:
#   ./scripts/contract_check.sh http://localhost:8000
#   MODEL_FILE=../models/model.joblib \
#     ./scripts/contract_check.sh http://localhost:8000 payloads/real.validation.json

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
INFRA_DIR=$(dirname "$SCRIPT_DIR")
REPO_DIR=$(dirname "$INFRA_DIR")

URL="${1:?usage: contract_check.sh <api-url> [payload.json]}"
URL="${URL%/}"
PAYLOAD="${2:-$INFRA_DIR/payloads/mock.json}"
REQUESTS="${REQUESTS:-200}"
SCRAPES="${SCRAPES:-10}"
PARALLEL="${PARALLEL:-8}"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

fail() { echo "CONTRACT FAILED: $*" >&2; exit 1; }
ok()   { echo "  OK   $*"; }

echo ">> Contract check of ${URL}"

# --- 1. Model file -------------------------------------------------------------
if [ -n "${MODEL_FILE:-}" ]; then
    [ -f "$MODEL_FILE" ] || fail "model file not found: ${MODEL_FILE}"
    size=$(wc -c < "$MODEL_FILE" | tr -d ' ')
    first=$(head -c 23 "$MODEL_FILE" | tr -d '\000')
    if [ "$first" = "version https://git-lfs" ]; then
        fail "${MODEL_FILE} is a Git LFS pointer (${size} bytes), not the model: copy the verified model from another PC (README section 15)"
    fi
    [ "$size" -ge 1024 ] || fail "${MODEL_FILE} is only ${size} bytes: not the model"

    # Reference: the single SHA-256 on the model.joblib line(s) of docs/versions.md
    expected=$(grep 'model.joblib' "$REPO_DIR/docs/versions.md" | grep -i 'sha-256' \
        | grep -oE '\b[0-9a-f]{64}\b' | sort -u || true)
    [ -n "$expected" ] || fail "no model SHA-256 found in docs/versions.md"
    [ "$(echo "$expected" | wc -l)" -eq 1 ] || fail "several model SHA-256 values in docs/versions.md"
    actual=$(sha256sum "$MODEL_FILE" | cut -d' ' -f1)
    [ "$actual" = "$expected" ] \
        || fail "SHA-256 of ${MODEL_FILE} is ${actual}, docs/versions.md expects ${expected}"
    ok "model file: ${size} bytes, SHA-256 matches docs/versions.md"
fi

[ -f "$PAYLOAD" ] || fail "payload file not found: ${PAYLOAD}"
if grep -q 'TO_FILL' "$PAYLOAD"; then
    fail "${PAYLOAD} is a template (TO_FILL values): use a filled payload"
fi

# --- 2. /health ------------------------------------------------------------------
code=$(curl -s -o "$TMP/health" -w '%{http_code}' --max-time 30 "${URL}/health") \
    || fail "no answer on ${URL}/health (curl exit $?)"
[ "$code" = "200" ] || fail "/health returned HTTP ${code} (expected 200): $(head -c 300 "$TMP/health")"
if grep -q '"model_status"' "$TMP/health" && ! grep -qE '"model_status": *"loaded"' "$TMP/health"; then
    fail "/health is 200 but the model is not loaded: $(head -c 300 "$TMP/health")"
fi
ok "/health 200: $(head -c 200 "$TMP/health")"

# --- 3. /metrics -------------------------------------------------------------------
code=$(curl -sL -o "$TMP/metrics" -w '%{http_code}' --max-time 30 "${URL}/metrics") \
    || fail "no answer on ${URL}/metrics (curl exit $?)"
[ "$code" = "200" ] || fail "/metrics returned HTTP ${code} after redirects (expected 200)"
grep -q '^inference_duration_seconds_count' "$TMP/metrics" \
    || fail "/metrics does not expose inference_duration_seconds (the dashboard needs it)"
ok "/metrics 200, inference_duration_seconds present"

# --- 4. One /predict -----------------------------------------------------------------
code=$(curl -s -o "$TMP/predict" -w '%{http_code}' --max-time 60 \
    -H 'Content-Type: application/json' --data-binary @- "${URL}/predict" < "$PAYLOAD") \
    || fail "no answer on ${URL}/predict (curl exit $?)"
[ "$code" = "200" ] || fail "/predict returned HTTP ${code} (expected 200): $(head -c 400 "$TMP/predict")"
for field in risk_class risk_probability inference_time_ms; do
    grep -q "\"${field}\"" "$TMP/predict" || fail "/predict response has no '${field}': $(head -c 400 "$TMP/predict")"
done
if grep -qE '"mock": *true' "$TMP/predict"; then KIND="MOCK"; else KIND="real"; fi
ok "/predict 200 (${KIND} API): $(head -c 200 "$TMP/predict")"

# --- 5. Counter aggregated over all workers ---------------------------------------------
# Sum of inference_duration_seconds_count as served by one scrape
read_count() {
    curl -fsL --max-time 30 "${URL}/metrics" \
        | awk '/^inference_duration_seconds_count[ {]/ { s += $NF } END { printf "%.0f\n", s }'
}

before=$(read_count) || fail "cannot read /metrics"
echo "  ..   sending ${REQUESTS} /predict requests (${PARALLEL} in parallel, so that every worker serves some)"

export URL PAYLOAD
# shellcheck disable=SC2016  # expanded by the child sh from the exported variables
seq 1 "$REQUESTS" | xargs -P "$PARALLEL" -I{} sh -c \
    'curl -s -o /dev/null -w "%{http_code}\n" --max-time 60 -H "Content-Type: application/json" --data-binary @- "${URL}/predict" < "${PAYLOAD}" || echo 000' \
    > "$TMP/codes" || true
n200=$(grep -c '^200$' "$TMP/codes" || true)
[ "$n200" -eq "$REQUESTS" ] \
    || fail "${n200}/${REQUESTS} requests returned 200; codes: $(sort "$TMP/codes" | uniq -c | tr -s ' \n' ' ')"
ok "${REQUESTS}/${REQUESTS} requests returned 200"

expected_count=$((before + REQUESTS))
for i in $(seq 1 "$SCRAPES"); do
    got=$(read_count) || fail "cannot read /metrics"
    if [ "$got" -ne "$expected_count" ]; then
        fail "scrape ${i}/${SCRAPES}: inference_duration_seconds_count = ${got}, expected ${expected_count} (${before} + ${REQUESTS}). The counter is not aggregated over the Uvicorn workers: /metrics must use a MultiProcessCollector registry when PROMETHEUS_MULTIPROC_DIR is set (HANDOVER.md)."
    fi
done
ok "inference_duration_seconds_count = ${expected_count} on ${SCRAPES}/${SCRAPES} scrapes (${before} + ${REQUESTS}): aggregated over all workers"

echo ">> Contract OK (${KIND} API)"
if [ "$KIND" = "MOCK" ]; then
    echo ">> MOCK API: this validates the tooling only, never an experiment result"
fi
