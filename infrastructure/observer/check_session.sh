#!/usr/bin/env bash

# Usage: ./check_session.sh        (observer PC, once Prometheus is running)
#
# Checks through Prometheus that the session declared in .env (ARM, CONFIG) is
# the one really running, before a campaign. Read-only: queries only.
#   - the targets of the arm are up and carry the labels arm and config
#   - the CPU and memory measured on the service equal configs/<config>.env
#       container: CFS quota and memory limit of the newest ai-service container
#       vm:        vCPU count and MemTotal of the guest (the kernel reserves a
#                  part of the RAM: 80 to 100 % of the allocation is accepted)
#   - the metrics used by the dashboard and the analysis are exposed
# Also tells whether predictions were already made (information only: the count
# is normally 0 before a campaign).
# ARM, CONFIG and PROM [http://localhost:${PROM_PORT:-9090}] can be set in the
# environment. Exits 1 if a check fails.

set -euo pipefail

cd "$(dirname "$0")"

# Read KEY=VALUE from a file without executing it (same rules as render_targets.sh)
file_value() {
    [ -f "$1" ] || return 0
    grep -E "^$2=" "$1" | tail -n 1 | cut -d= -f2- \
        | sed -e 's/\r$//' -e 's/[[:space:]]#.*$//' -e 's/[[:space:]]*$//' \
              -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'$/\1/" || true
}

ARM="${ARM:-$(file_value .env ARM)}"
CONFIG="${CONFIG:-$(file_value .env CONFIG)}"
PROM_PORT="${PROM_PORT:-$(file_value .env PROM_PORT)}"
PROM="${PROM:-http://localhost:${PROM_PORT:-9090}}"
PROM="${PROM%/}"

case "$ARM" in container|vm) ;; *) echo "ARM must be 'container' or 'vm' (got '${ARM}')" >&2; exit 1 ;; esac
case "$CONFIG" in C1|C2|C3|C4) ;; *) echo "CONFIG must be C1, C2, C3 or C4 (got '${CONFIG}')" >&2; exit 1 ;; esac

ENV_FILE="../configs/${CONFIG,,}.env"
EXP_CPU=$(file_value "$ENV_FILE" CPU_LIMIT)
EXP_MEM=$(file_value "$ENV_FILE" MEM_LIMIT)
[[ "$EXP_CPU" =~ ^[0-9]+$ && "$EXP_MEM" =~ ^[0-9]+g$ ]] \
    || { echo "Unexpected CPU_LIMIT or MEM_LIMIT in ${ENV_FILE}" >&2; exit 1; }
EXP_BYTES=$(( ${EXP_MEM%g} * 1024 * 1024 * 1024 ))

curl -fsS --max-time 5 "${PROM}/-/ready" > /dev/null \
    || { echo "Prometheus does not answer at ${PROM}" >&2; exit 1; }

# Value of a PromQL expression returning at most one series (empty if no data
# or if the query fails: the check that uses it then fails)
query() {
    curl -fsS --max-time 10 -G "${PROM}/api/v1/query" --data-urlencode "query=$1" \
        | sed -n 's/.*"value":\[[^,]*,"\([^"]*\)"\].*/\1/p' || true
}

FAIL=0
ok()  { echo "  OK    $*"; }
bad() { echo "  FAIL  $*"; FAIL=1; }

equal() {   # name, expected, actual
    if [ "$2" = "$3" ]; then ok "$1 = $3"; else bad "$1: expected $2, got '${3:-no data}'"; fi
}

has_data() {   # name, selector
    local n
    n=$(query "count($2)")
    if [ -n "$n" ]; then ok "$1"; else bad "$1: no data"; fi
}

echo ">> Session declared: ARM=${ARM} CONFIG=${CONFIG} (${PROM})"

API="job=\"ai-service\",arm=\"${ARM}\",config=\"${CONFIG}\""
equal "target ai-service up, labels arm=${ARM} config=${CONFIG}" 1 "$(query "sum(up{${API}})")"

if [ "$ARM" = "container" ]; then
    equal "target cadvisor up" 1 "$(query 'sum(up{job="cadvisor",arm="container"})')"

    # Asked to Prometheus itself, not to the series: real duplicate targets only
    equal "cAdvisor scraped once" 1 \
        "$(curl -fsS --max-time 10 "${PROM}/api/v1/targets?state=active" \
            | grep -oE '"scrapeUrl":"[^"]*:8080/metrics"' | wc -l | tr -d ' ' || true)"

    # Newest container only: the series of a replaced one last up to 5 min.
    # "max by (id)" counts a container once: after a new prometheus.yml, its old
    # series (other labels, same id) also last up to 5 min next to the new ones
    NEW='and on(id) topk(1, container_start_time_seconds{name="ai-service"})'
    equal "profile label of the deployed container is ${CONFIG}" 1 \
        "$(query "count(max by (id) (container_start_time_seconds{name=\"ai-service\",container_label_experiment_config=\"${CONFIG}\"} ${NEW}))")"
    equal "CPU limit (cores)" "$EXP_CPU" \
        "$(query "sum(max by (id) (container_spec_cpu_quota{name=\"ai-service\"} / container_spec_cpu_period{name=\"ai-service\"} ${NEW}))")"
    equal "memory limit (bytes)" "$EXP_BYTES" \
        "$(query "sum(max by (id) (container_spec_memory_limit_bytes{name=\"ai-service\"} ${NEW}))")"

    # Label "config" added by Prometheus (metric_relabel_configs of prometheus.yml)
    CT="name=\"ai-service\",arm=\"container\",config=\"${CONFIG}\""
    has_data "container_cpu_usage_seconds_total, label config=${CONFIG}" "container_cpu_usage_seconds_total{${CT}}"
    has_data "container_memory_working_set_bytes, label config=${CONFIG}" "container_memory_working_set_bytes{${CT}}"
else
    VM="arm=\"vm\",config=\"${CONFIG}\""
    equal "target node up" 1 "$(query "sum(up{job=\"node\",${VM}})")"
    equal "target process up" 1 "$(query "sum(up{job=\"process\",${VM}})")"
    equal "vCPU of the guest" "$EXP_CPU" "$(query "count(count by (cpu) (node_cpu_seconds_total{${VM}}))")"

    TOTAL=$(query "max(node_memory_MemTotal_bytes{${VM}})")
    if awk -v t="${TOTAL:-0}" -v e="$EXP_BYTES" 'BEGIN { exit !(t >= 0.8 * e && t <= e) }'; then
        ok "guest MemTotal = ${TOTAL} bytes, for ${EXP_BYTES} allocated"
    else
        bad "guest MemTotal: expected 80-100 % of ${EXP_BYTES}, got '${TOTAL:-no data}'"
    fi

    has_data node_memory_MemAvailable_bytes "node_memory_MemAvailable_bytes{${VM}}"
    has_data "namedprocess_namegroup_cpu_seconds_total (ai-service)" \
        "namedprocess_namegroup_cpu_seconds_total{groupname=\"ai-service\",${VM}}"
    has_data "namedprocess_namegroup_memory_bytes resident (ai-service)" \
        "namedprocess_namegroup_memory_bytes{groupname=\"ai-service\",memtype=\"resident\",${VM}} > 0"
fi

# Exposed by the API as soon as it starts, even with a count of 0
has_data "inference_duration_seconds_count exposed" "inference_duration_seconds_count{${API}}"
has_data "inference_duration_seconds_sum exposed" "inference_duration_seconds_sum{${API}}"

# Exposed by the real API only
if [ -n "$(query "count(http_request_duration_seconds_count{${API}})")" ]; then
    ok "http_request_duration_seconds_count"
else
    echo "  WARN  http_request_duration_seconds_count: no data (mock API? its numbers are never results)"
fi

# Information only, never a failure
PREDICTIONS=$(query "sum(inference_duration_seconds_count{${API}})")
case "$PREDICTIONS" in
    "") echo "  INFO  predictions: unknown (metric not exposed)" ;;
    0)  echo "  INFO  predictions: 0, none observed yet (normal before a campaign)" ;;
    *)  echo "  INFO  predictions: ${PREDICTIONS} since the API started" ;;
esac

if [ "$FAIL" -ne 0 ]; then
    echo "ERROR: the running session is not the declared one: do not measure" >&2
    exit 1
fi

echo ">> Session OK: ARM=${ARM} CONFIG=${CONFIG}"
