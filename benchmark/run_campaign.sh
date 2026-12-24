#!/usr/bin/env bash
set -euo pipefail

ENV_NAME=${ENV_NAME:?Set ENV_NAME to docker, vm, or azure}
HOST=${HOST:?Set HOST to the confirmed API base URL}
MODE=${MODE:-pilot}
EXPERIMENT_MODE=${EXPERIMENT_MODE:-steady_state}
LOAD_LEVELS=${LOAD_LEVELS:-"10 50 100"}
MEASURE=${MEASURE:-}
SPAWN=${SPAWN:-}
REPS=${REPS:-3}
EXTRA=${EXTRA:-}
INTER_RUN_PAUSE_SECONDS=${INTER_RUN_PAUSE_SECONDS:-60}

WARMUP_C1=${WARMUP_C1:-60}
WARMUP_C2=${WARMUP_C2:-60}
WARMUP_C3=${WARMUP_C3:-60}
WARMUP_C4=${WARMUP_C4:-60}
WARMUP_AZURE=${WARMUP_AZURE:-60}
OBSERVATION_WINDOW_SECONDS=${OBSERVATION_WINDOW_SECONDS:-30}
STABILITY_TOLERANCE=${STABILITY_TOLERANCE:-}
CONSECUTIVE_STABILITY_WINDOWS=${CONSECUTIVE_STABILITY_WINDOWS:-}
PAYLOAD_ORDER=${PAYLOAD_ORDER:-deterministic}
PAYLOAD_SEED=${PAYLOAD_SEED:-0}
PAYLOAD_FILE=${PAYLOAD_FILE:?Set PAYLOAD_FILE to the team-approved payload file}
MODEL_FILE=${MODEL_FILE:-models/model.joblib}
EXPECTED_STATUS_CODE=${EXPECTED_STATUS_CODE:-200}
COLD_START_HEALTH_TIMEOUT=${COLD_START_HEALTH_TIMEOUT:-900}
COLD_START_POLL_INTERVAL=${COLD_START_POLL_INTERVAL:-1}

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT_DIR"

for command_name in curl git jq sha256sum locust python3; do
  if ! command -v "$command_name" >/dev/null 2>&1; then
    echo "Missing required command: $command_name" >&2
    exit 2
  fi
done
die() {
  echo "$*" >&2
  exit 2
}

append_warmup_error() {
  local message=$1
  if [[ -n "$warmup_error" ]]; then
    warmup_error+=$'\n'
  fi
  warmup_error+="$message"
}

positive_integer() {
  [[ "$1" =~ ^[1-9][0-9]*$ ]]
}

positive_finite_number() {
  python3 - "$1" <<'PY'
import math
import sys

try:
    value = float(sys.argv[1])
except ValueError:
    raise SystemExit(1)
raise SystemExit(0 if math.isfinite(value) and value > 0 else 1)
PY
}

[[ "$MODE" == "pilot" || "$MODE" == "official" ]] || die "MODE must be pilot or official."
[[ "$EXPERIMENT_MODE" == "steady_state" || "$EXPERIMENT_MODE" == "cold_start" ]] ||
  die "EXPERIMENT_MODE must be steady_state or cold_start."
positive_integer "$REPS" || die "REPS must be a positive integer."
[[ "$INTER_RUN_PAUSE_SECONDS" =~ ^(0|[1-9][0-9]*)$ ]] ||
  die "INTER_RUN_PAUSE_SECONDS must be a non-negative integer."
positive_integer "$OBSERVATION_WINDOW_SECONDS" ||
  die "OBSERVATION_WINDOW_SECONDS must be a positive integer."
if [[ "$EXPERIMENT_MODE" == "steady_state" ]]; then
  [[ -n "$MEASURE" ]] || die "Set MEASURE to the pilot-confirmed Locust duration."
  [[ -n "$SPAWN" ]] || die "Set SPAWN to the pilot-confirmed Locust spawn rate."
  [[ "$MEASURE" =~ ^[1-9][0-9]*[smh]$ ]] ||
    die "MEASURE must be a positive Locust duration such as 30s, 5m, or 1h."
  positive_finite_number "$SPAWN" || die "SPAWN must be a finite positive number."
else
  positive_finite_number "$COLD_START_HEALTH_TIMEOUT" ||
    die "COLD_START_HEALTH_TIMEOUT must be a finite positive number."
  positive_finite_number "$COLD_START_POLL_INTERVAL" ||
    die "COLD_START_POLL_INTERVAL must be a finite positive number."
fi
positive_integer "$EXPECTED_STATUS_CODE" &&
  (( 10#$EXPECTED_STATUS_CODE >= 100 && 10#$EXPECTED_STATUS_CODE <= 599 )) ||
  die "EXPECTED_STATUS_CODE must be an integer from 100 through 599."
export EXPECTED_STATUS_CODE
[[ "$PAYLOAD_ORDER" == "deterministic" || "$PAYLOAD_ORDER" == "random" ]] ||
  die "PAYLOAD_ORDER must be deterministic or random."
[[ "$PAYLOAD_SEED" =~ ^-?[0-9]+$ ]] || die "PAYLOAD_SEED must be an integer."
[[ "$ENV_NAME" == "docker" || "$ENV_NAME" == "vm" || "$ENV_NAME" == "azure" ]] ||
  die "ENV_NAME must be docker, vm, or azure."

if [[ "$MODE" == "official" ]]; then
  (( 10#$REPS >= 3 )) || die "Official campaigns require at least 3 repetitions."
  [[ "${API_CONTRACT_CONFIRMED:-0}" == "1" ]] ||
    die "Official campaigns require API_CONTRACT_CONFIRMED=1 after team confirmation."
  export OFFICIAL_CAMPAIGN=1 STRICT_RESPONSE_VALIDATION=1
else
  export OFFICIAL_CAMPAIGN=0
fi

case "$ENV_NAME" in
  docker|vm)
    [[ -n "${PROFILES:-}" ]] || die "Set PROFILES to the confirmed local profiles."
    for profile in $PROFILES; do
      case "$profile" in
        C1|c1) ;;
        C2|c2) ;;
        C3|c3) ;;
        C4|c4) ;;
        *) die "Unsupported local profile '$profile'; choose confirmed C1-C4 profiles only." ;;
      esac
    done
    ;;
  azure)
    [[ -n "${PROFILE:-}" ]] || die "Set PROFILE to the confirmed Azure resource configuration."
    [[ "$PROFILE" =~ ^[A-Za-z0-9._-]+$ ]] || die "PROFILE contains unsupported filename characters."
    PROFILES=$PROFILE
    ;;
esac

load_count=0
declare -A seen_loads=()
normalized_loads=()
for users in $LOAD_LEVELS; do
  positive_integer "$users" || die "Every LOAD_LEVELS entry must be a positive integer."
  [[ -z "${seen_loads[$users]:-}" ]] || die "LOAD_LEVELS must not contain duplicates."
  seen_loads[$users]=1
  normalized_loads+=("$users")
  load_count=$((load_count + 1))
done
(( load_count > 0 )) || die "LOAD_LEVELS must contain at least one level."
LOAD_LEVELS=$(printf '%s ' "${normalized_loads[@]}")
if [[ "$ENV_NAME" == "azure" ]]; then
  (( 10#$REPS == 3 )) || die "Azure campaigns require exactly 3 repetitions."
  if [[ "$EXPERIMENT_MODE" == "steady_state" ]]; then
    (( load_count == 3 )) || die "Azure steady-state campaigns require 3 load levels."
  fi
fi

for warmup_value in "$WARMUP_C1" "$WARMUP_C2" "$WARMUP_C3" "$WARMUP_C4" "$WARMUP_AZURE"; do
  positive_integer "$warmup_value" ||
    die "Every profile warm-up duration must be a positive integer."
done
for profile in $PROFILES; do
  profile_upper=${profile^^}
  case "$profile_upper" in
    C1) warmup_seconds=$WARMUP_C1 ;;
    C2) warmup_seconds=$WARMUP_C2 ;;
    C3) warmup_seconds=$WARMUP_C3 ;;
    C4) warmup_seconds=$WARMUP_C4 ;;
    *) warmup_seconds=$WARMUP_AZURE ;;
  esac
  positive_integer "$warmup_seconds" ||
    die "Warm-up duration for $profile must be a positive integer."
done

if [[ "$PAYLOAD_FILE" != /* && ! "$PAYLOAD_FILE" =~ ^[A-Za-z]:[\\/].* ]]; then
  PAYLOAD_FILE="$ROOT_DIR/$PAYLOAD_FILE"
fi
[[ -f "$PAYLOAD_FILE" ]] || die "Payload file not found: $PAYLOAD_FILE"
export PAYLOAD_FILE PAYLOAD_ORDER PAYLOAD_SEED

payload_count=$(python3 - "$PAYLOAD_FILE" <<'PY'
import json
import sys

try:
    with open(sys.argv[1], encoding="utf-8") as source:
        payload = json.load(source)
except (OSError, json.JSONDecodeError) as exc:
    print(f"Payload configuration error: {exc}", file=sys.stderr)
    raise SystemExit(2)

if isinstance(payload, dict):
    count = 1
elif isinstance(payload, list) and payload and all(isinstance(item, dict) for item in payload):
    count = len(payload)
else:
    print("Payload file must contain one object or a non-empty array of objects.", file=sys.stderr)
    raise SystemExit(2)
print(count)
PY
) || die "Invalid payload file."

mkdir -p "$ROOT_DIR/benchmark/results/raw"
commit=$(git -C "$ROOT_DIR" rev-parse HEAD)
model_sha=""
model_path=$MODEL_FILE
if [[ "$model_path" != /* && ! "$model_path" =~ ^[A-Za-z]:[\\/].* ]]; then
  model_path="$ROOT_DIR/$model_path"
fi
if [[ -f "$model_path" ]]; then
  model_sha=$(sha256sum "$model_path" | awk '{print $1}')
fi

write_manifest() {
  local manifest=$1
  jq -n \
    --arg env "$ENV_NAME" --arg profile "$profile" \
    --argjson users "${users:-null}" --argjson rep "$rep" \
    --arg mode "$MODE" --arg experiment_mode "$EXPERIMENT_MODE" \
    --arg status "$status" --arg execution_status "$execution_status" \
    --argjson execution_started "$execution_started" \
    --arg request_status "$request_status" --arg protocol_validity "$protocol_validity" \
    --arg reason "$reason" --arg commit "$commit" --arg model_sha "$model_sha" \
    --arg payload_file "$PAYLOAD_FILE" --arg payload_order "$PAYLOAD_ORDER" \
    --arg payload_seed "$PAYLOAD_SEED" --argjson payload_count "$payload_count" \
    --arg measure "$MEASURE" --arg spawn "$SPAWN" \
    --argjson inter_run_pause "$INTER_RUN_PAUSE_SECONDS" \
    --argjson load_order "$load_order_json" --argjson load_order_seed "$load_order_seed" \
    --argjson warmup_duration "$warmup_manifest_duration" --argjson warmup_start "$warmup_start" \
    --argjson warmup_end "$warmup_end" --arg warmup_status "$warmup_status" \
    --arg warmup_error "$warmup_error" --argjson coverage "$coverage_json" \
    --argjson measurement_start "$measurement_start" --argjson measurement_end "$measurement_end" \
    --arg measurement_error "$measurement_error" --argjson failure_count "$failure_count" \
    --arg observations_file "$observations_file" \
    --argjson observation_window "$OBSERVATION_WINDOW_SECONDS" \
    --arg stability_tolerance "$STABILITY_TOLERANCE" \
    --arg consecutive_windows "$CONSECUTIVE_STABILITY_WINDOWS" \
    --arg observer_cpu_check "$observer_cpu_check" \
    --arg target_isolation_check "$target_isolation_check" \
    --arg resource_limits_check "$resource_limits_check" \
    --arg no_restart_oom_check "$no_restart_oom_check" \
    --arg prometheus_status "$prometheus_status" \
    --argjson cold_result "$cold_result_json" \
    '{
      env:$env, profile:$profile, users:$users, repetition:$rep,
      mode:$mode, experiment_mode:$experiment_mode, status:$status,
      execution_started:$execution_started,
      execution_status:$execution_status, request_status:$request_status,
      protocol_validity:$protocol_validity, status_reason:$reason,
      commit:$commit, model_sha256:$model_sha,
      payloads:{file:$payload_file,count:$payload_count,order:$payload_order,seed:$payload_seed},
      load_order:{users:$load_order,seed:$load_order_seed},
      load_settings:{
        measure:(if $experiment_mode == "steady_state" then $measure else null end),
        spawn_rate:(if $experiment_mode == "steady_state" then $spawn else null end),
        inter_run_pause_seconds:$inter_run_pause
      },
      warmup:{duration_seconds:$warmup_duration,start:$warmup_start,end:$warmup_end,
              status:$warmup_status,error:$warmup_error,payload_coverage:$coverage},
      measurement:{start:$measurement_start,end:$measurement_end,error:$measurement_error,
                   locust_failure_count:$failure_count,observations_file:$observations_file},
      cold_start:$cold_result,
      observer_checks:{cpu:$observer_cpu_check,target_isolation:$target_isolation_check,
                       resource_limits:$resource_limits_check,no_restart_or_oom:$no_restart_oom_check},
      prometheus:{status:$prometheus_status,
                  window:(if $experiment_mode == "steady_state"
                          then {start:$measurement_start,end:$measurement_end,exclude_warmup:true}
                          else null end)},
      stability:{observation_window_seconds:$observation_window,
                 tolerance:$stability_tolerance,consecutive_windows:$consecutive_windows,
                 assessment:"not_scientifically_decided"}
    }' > "$manifest"
}

for profile in $PROFILES; do
  profile_upper=${profile^^}
  case "$profile_upper" in
    C1) warmup_seconds=$WARMUP_C1 ;;
    C2) warmup_seconds=$WARMUP_C2 ;;
    C3) warmup_seconds=$WARMUP_C3 ;;
    C4) warmup_seconds=$WARMUP_C4 ;;
    *) warmup_seconds=$WARMUP_AZURE ;;
  esac
  output_dir="$ROOT_DIR/benchmark/results/raw/${ENV_NAME}_${profile}_${EXPERIMENT_MODE}"
  mkdir -p "$output_dir"
  summary_file="${output_dir}/campaign_summary.json"
  rm -f "$summary_file"
  campaign_manifest_paths=()
  if [[ "$EXPERIMENT_MODE" == "cold_start" ]]; then
    expected_runs_per_repetition=1
  else
    expected_runs_per_repetition=$load_count
  fi

  for ((rep=1; rep<=10#$REPS; rep++)); do
    if [[ "$EXPERIMENT_MODE" == "cold_start" ]]; then
      load_order_json='[]'
      load_order_seed=0
      users=null
      run="$output_dir/rep${rep}"
      run_users=()
    else
      if [[ -n "${LOAD_ORDER_SEED:-}" ]]; then
        [[ "$LOAD_ORDER_SEED" =~ ^[0-9]+$ ]] || die "LOAD_ORDER_SEED must be a non-negative integer."
        load_order_seed=$((LOAD_ORDER_SEED + rep))
      else
        load_order_seed=$(python3 -c 'import secrets; print(secrets.randbits(32))')
      fi
      load_order_json=$(python3 - "$LOAD_LEVELS" "$load_order_seed" <<'PY'
import json
import random
import sys

levels = [int(value) for value in sys.argv[1].split()]
random.Random(int(sys.argv[2])).shuffle(levels)
print(json.dumps(levels))
PY
)
      readarray -t run_users < <(jq -r '.[]' <<< "$load_order_json")
    fi

    if [[ "$EXPERIMENT_MODE" == "cold_start" ]]; then
      runs=("$run")
    else
      runs=()
      for users in "${run_users[@]}"; do
        runs+=("${output_dir}/rep${rep}_u${users}")
      done
    fi
    run_index=0

    for run in "${runs[@]}"; do
      if [[ "$EXPERIMENT_MODE" == "cold_start" ]]; then users=null; else users=${run##*_u}; fi
      manifest="${run}_manifest.json"
      coverage_file="${run}_warmup_payload_coverage.json"
      rm -f "$coverage_file"
      run_id=$(python3 -c 'import uuid; print(uuid.uuid4())')
      export PAYLOAD_COVERAGE_FILE="$coverage_file" PAYLOAD_COVERAGE_RUN_ID="$run_id"

      status=invalid
      execution_status=not_started
      execution_started=false
      request_status=not_measured
      protocol_validity=not_evaluated
      reason=""
      observer_cpu_check=${OBSERVER_CPU_CHECK:-pending_infrastructure_config}
      target_isolation_check=${TARGET_ISOLATION_CHECK:-pending}
      resource_limits_check=${RESOURCE_LIMITS_CHECK:-pending}
      no_restart_oom_check=${NO_RESTART_OOM_CHECK:-pending}
      prometheus_status=pending_infrastructure_config
      warmup_status=not_started
      warmup_error=""
      warmup_manifest_duration=$warmup_seconds
      warmup_start=null
      warmup_end=null
      coverage_json=null
      measurement_start=null
      measurement_end=null
      measurement_error=""
      failure_count=0
      observations_file=""
      cold_result_json=null
      load_order_seed=${load_order_seed:-0}
      [[ "$EXPERIMENT_MODE" == "cold_start" ]] && load_order_json='[]'

      if [[ "$EXPERIMENT_MODE" == "cold_start" ]]; then
        warmup_manifest_duration=null
        if [[ ! -t 0 ]]; then
          reason="Cold-start run requires interactive confirmation of a manual controlled reset."
        else
          read -r -p "Manually reset and verify $HOST for cold-start repetition $rep. Type RESET_CONFIRMED to continue: " confirmation
          if [[ "$confirmation" != "RESET_CONFIRMED" ]]; then
            reason="Manual controlled reset was not confirmed."
          else
            rm -f "${run}_cold_start.json"
            warmup_status=not_applicable
            unset PAYLOAD_COVERAGE_FILE PAYLOAD_COVERAGE_RUN_ID
            measurement_start=$(python3 -c 'import time; print(time.time())')
            cold_file="${run}_cold_start.json"
            execution_started=true
            if python3 "$ROOT_DIR/benchmark/cold_start_probe.py" \
              --host "$HOST" --payload-file "$PAYLOAD_FILE" --output "$cold_file" \
              --health-timeout "$COLD_START_HEALTH_TIMEOUT" \
              --poll-interval "$COLD_START_POLL_INTERVAL"; then
              execution_status=successful
              request_status=$(jq -r '.first_prediction.status' "$cold_file")
              cold_result_json=$(cat "$cold_file")
              measurement_end=$(python3 -c 'import time; print(time.time())')
              if [[ "$request_status" == "successful" ]]; then
                reason="Cold-start probe completed; official validity still requires confirmed protocol checks and infrastructure metrics."
              else
                reason=$(jq -r '.first_prediction.error // "First prediction failed."' "$cold_file")
              fi
            else
              execution_status=failed
              request_status=failed
              measurement_end=$(python3 -c 'import time; print(time.time())')
              [[ -f "$cold_file" ]] && cold_result_json=$(cat "$cold_file")
              reason="Cold-start availability or first-prediction probe failed."
            fi
          fi
        fi
        if [[ "$execution_status" == "not_started" ]]; then
          request_status=not_measured
          warmup_status=not_applicable
        fi
      else
        if ! curl -fsS "${HOST%/}/health" >/dev/null; then
          execution_status=failed
          warmup_status=failed
          reason="API health check failed before warm-up."
        else
          warmup_start=$(python3 -c 'import time; print(time.time())')
          warmup_log="${run}_warmup.log"
          execution_started=true
          if locust -f "$ROOT_DIR/benchmark/locust/locustfile.py" \
            --headless -u "$users" -r "$SPAWN" -t "${warmup_seconds}s" \
            --host "$HOST" --csv "${run}_warmup" $EXTRA > "$warmup_log" 2>&1; then
            execution_status=successful
            warmup_status=successful
          else
            execution_status=failed
            warmup_status=failed
            warmup_error=$(tail -n 20 "$warmup_log")
          fi
          warmup_end=$(python3 -c 'import time; print(time.time())')

          if [[ -f "$coverage_file" ]]; then
            coverage_json=$(python3 - "$coverage_file" "$run_id" "$payload_count" "$warmup_start" "$warmup_end" <<'PY'
import json
import math
import sys

path, run_id, count_text, start_text, end_text = sys.argv[1:]
expected_count = int(count_text)
start, end = float(start_text), float(end_text)
data = None
try:
    with open(path, encoding="utf-8") as source:
        data = json.load(source)
    if not isinstance(data, dict):
        raise ValueError("Coverage root must be a JSON object.")

    selected = data["selected_payload_indices"]
    payloads = data["payloads"]
    failures = data["failures"]
    generated_value = data["generated_at_epoch"]
    if type(generated_value) not in (int, float):
        raise ValueError("Coverage timestamp must be a JSON number.")
    generated = float(generated_value)
    if data["run_id"] != run_id:
        raise ValueError("Coverage run ID does not match the current run.")
    if not math.isfinite(generated) or not start <= generated <= end + 5:
        raise ValueError("Coverage timestamp is outside the current warm-up window.")
    if type(data["selected_payload_count"]) is not int or data["selected_payload_count"] != expected_count:
        raise ValueError("Selected payload count does not match the payload file.")
    if (
        not isinstance(selected, list)
        or any(type(index) is not int for index in selected)
        or len(selected) != expected_count
        or len(set(selected)) != expected_count
        or set(selected) != set(range(expected_count))
    ):
        raise ValueError("Selected payload indices are missing, duplicated, or unexpected.")
    if not isinstance(payloads, list) or len(payloads) != expected_count:
        raise ValueError("Per-payload counters are missing or incomplete.")
    if not isinstance(failures, list):
        raise ValueError("Coverage failures must be an array.")

    def nonnegative_integer(value, label):
        if type(value) is not int or value < 0:
            raise ValueError(f"{label} must be a non-negative integer.")
        return value

    payload_by_index = {}
    for item in payloads:
        if not isinstance(item, dict):
            raise ValueError("Each payload counter must be an object.")
        index = item.get("payload_index")
        if type(index) is not int or index not in selected or index in payload_by_index:
            raise ValueError("Per-payload indices are invalid or duplicated.")
        sent = nonnegative_integer(item.get("requests_sent"), "Payload requests_sent")
        succeeded = nonnegative_integer(item.get("requests_succeeded"), "Payload requests_succeeded")
        failed = nonnegative_integer(item.get("requests_failed"), "Payload requests_failed")
        if sent != succeeded + failed:
            raise ValueError(f"Payload {index} request counters do not add up.")
        payload_by_index[index] = {
            "requests_sent": sent,
            "requests_succeeded": succeeded,
            "requests_failed": failed,
        }
    if set(payload_by_index) != set(selected):
        raise ValueError("A selected payload has no counter record.")

    requests_sent = nonnegative_integer(data.get("requests_sent"), "requests_sent")
    requests_succeeded = nonnegative_integer(
        data.get("requests_succeeded"), "requests_succeeded"
    )
    requests_failed = nonnegative_integer(data.get("requests_failed"), "requests_failed")
    if requests_sent != sum(item["requests_sent"] for item in payload_by_index.values()):
        raise ValueError("Aggregate requests_sent does not match per-payload counters.")
    if requests_succeeded != sum(item["requests_succeeded"] for item in payload_by_index.values()):
        raise ValueError("Aggregate requests_succeeded does not match per-payload counters.")
    if requests_failed != sum(item["requests_failed"] for item in payload_by_index.values()):
        raise ValueError("Aggregate requests_failed does not match per-payload counters.")

    failed_by_index = {index: 0 for index in selected}
    for failure in failures:
        if not isinstance(failure, dict):
            raise ValueError("Each request failure must be an object.")
        index = failure.get("payload_index")
        if type(index) is not int or index not in failed_by_index:
            raise ValueError("A request failure refers to an unselected payload.")
        if not isinstance(failure.get("error"), str) or not failure["error"].strip():
            raise ValueError(f"Request failure for payload {index} has no error detail.")
        failed_by_index[index] += 1
    if len(failures) != requests_failed:
        raise ValueError("Failure details do not match requests_failed.")
    if any(failed_by_index[index] != payload_by_index[index]["requests_failed"] for index in selected):
        raise ValueError("Per-payload failure details do not match failure counters.")

    succeeded = sorted(
        index for index in selected
        if payload_by_index[index]["requests_succeeded"] > 0
    )
    reported_successes = data.get("successful_payload_indices")
    if (
        not isinstance(reported_successes, list)
        or any(type(index) is not int for index in reported_successes)
        or reported_successes != succeeded
    ):
        raise ValueError("successful_payload_indices does not match request counters.")
    success_counts = data.get("successful_request_count_by_index")
    expected_success_counts = {
        str(index): payload_by_index[index]["requests_succeeded"]
        for index in selected
        if payload_by_index[index]["requests_succeeded"] > 0
    }
    if (
        not isinstance(success_counts, dict)
        or set(success_counts) != set(expected_success_counts)
        or any(
            type(success_counts[index]) is not int
            or success_counts[index] != expected_count
            for index, expected_count in expected_success_counts.items()
        )
    ):
        raise ValueError("Successful request counts by payload are inconsistent.")

    complete = len(succeeded) == expected_count
    expected_status = "complete" if complete else "incomplete"
    if data.get("status") != expected_status:
        raise ValueError("Coverage status does not match successful payload counters.")
    result = {
        "status": expected_status,
        "generated_by_run_id": run_id,
        "selected_payload_indices": selected,
        "selected_payload_count": expected_count,
        "requests_sent": requests_sent,
        "requests_succeeded": requests_succeeded,
        "requests_failed": requests_failed,
        "successful_payload_indices": succeeded,
        "failures": failures,
        "rule": (
            "Each selected payload needs at least one successful, fully validated "
            "POST /predict; failed attempts remain recorded and do not alone negate "
            "coverage when each payload also has a success."
        ),
    }
    if not complete:
        result["error"] = (
            "At least one selected payload has no successful, fully validated "
            "POST /predict request."
        )
    print(json.dumps(result))
except (OSError, ValueError, KeyError, TypeError, json.JSONDecodeError) as exc:
    result = {
        "status": "invalid",
        "error": str(exc) or "Coverage data failed structural or freshness validation.",
    }
    if isinstance(data, dict):
        for key in (
            "selected_payload_indices",
            "selected_payload_count",
            "requests_sent",
            "requests_succeeded",
            "requests_failed",
            "successful_payload_indices",
            "failures",
        ):
            if key in data:
                result[key] = data[key]
    print(json.dumps(result))
PY
)
            coverage_status=$(jq -r '.status' <<< "$coverage_json")
            if [[ "$coverage_status" != "complete" ]]; then
              warmup_status=failed
              coverage_error=$(jq -r '.error // "Not every selected payload had a successful /predict request."' <<< "$coverage_json")
              append_warmup_error "$coverage_error"
            else
              warmup_failed_requests=$(jq -r '.requests_failed' <<< "$coverage_json")
              if (( warmup_failed_requests > 0 )); then
                append_warmup_error \
                  "$warmup_failed_requests failed /predict request(s) occurred during warm-up; payload-indexed details are retained in payload_coverage.failures."
              fi
            fi
          else
            coverage_json='{"status":"invalid","error":"Coverage file missing for current run."}'
            warmup_status=failed
            coverage_error="Coverage file was absent or not generated by this run."
            append_warmup_error "$coverage_error"
          fi

          if [[ "$warmup_status" == "successful" ]]; then
            unset PAYLOAD_COVERAGE_FILE PAYLOAD_COVERAGE_RUN_ID
            measurement_start=$(python3 -c 'import time; print(time.time())')
            measurement_log="${run}_measurement.log"
            locust_exit=0
            if locust -f "$ROOT_DIR/benchmark/locust/locustfile.py" \
              --headless -u "$users" -r "$SPAWN" -t "$MEASURE" \
              --host "$HOST" --csv "$run" --csv-full-history $EXTRA \
              > "$measurement_log" 2>&1; then
              execution_status=successful
            else
              locust_exit=$?
              execution_status=failed
              measurement_error=$(tail -n 20 "$measurement_log")
            fi
            measurement_end=$(python3 -c 'import time; print(time.time())')
            stats_file="${run}_stats.csv"
            if [[ "$execution_status" == "successful" && -f "$stats_file" ]]; then
              stats_result=$(python3 - "$stats_file" <<'PY'
import csv
import sys

try:
    with open(sys.argv[1], encoding="utf-8-sig", newline="") as source:
        rows = list(csv.DictReader(source))
    aggregated = next(row for row in rows if row.get("Name") == "Aggregated")
    print(f'{int(float(aggregated.get("Request Count", "0")))} {int(float(aggregated.get("Failure Count", "0")))}')
except (OSError, ValueError, StopIteration):
    print("-1 -1")
PY
)
              read -r request_count failure_count <<< "$stats_result"
              request_status=successful
              if (( request_count <= 0 )); then
                request_status=failed
                measurement_error="Locust produced no measured requests."
              elif (( failure_count > 0 )); then
                request_status=failed
                measurement_error="$failure_count Locust HTTP or response-validation failures."
              fi
            else
              execution_status=failed
              request_status=not_measured
              measurement_error="Locust stats CSV is missing or invalid."
            fi

            observations_file="${run}_observations.json"
            python3 - "$run" "$OBSERVATION_WINDOW_SECONDS" "$measurement_start" "$measurement_end" "$observations_file" <<'PY'
import csv
import json
import sys

prefix, window_text, start_text, end_text, output = sys.argv[1:]
window = int(window_text)
start, end = float(start_text), float(end_text)
observations = []
try:
    with open(prefix + "_stats_history.csv", encoding="utf-8-sig", newline="") as source:
        rows = list(csv.DictReader(source))
except OSError:
    rows = []
for row in rows:
    if row.get("Name") != "Aggregated":
        continue
    try:
        timestamp = float(row.get("Timestamp", 0))
    except ValueError:
        continue
    if start <= timestamp <= end:
        observations.append({
            "timestamp": timestamp,
            "latency_mean_ms": row.get("Average Response Time"),
            "latency_p95_ms": row.get("95%"),
            "latency_p99_ms": row.get("99%"),
            "throughput_req_s": row.get("Requests/s"),
        })
buckets = {}
for observation in observations:
    bucket = start + int((observation["timestamp"] - start) // window) * window
    buckets.setdefault(bucket, []).append(observation)
with open(output, "w", encoding="utf-8") as target:
    json.dump({
        "observation_window_seconds": window,
        "measurement_start": start,
        "measurement_end": end,
        "windows": [{"start": key, "end": min(key + window, end), "samples": value}
                    for key, value in sorted(buckets.items())],
        "stability_assessment": "not_scientifically_decided",
    }, target, indent=2)
PY
          else
            request_status=not_measured
            reason="Warm-up failed or payload coverage was incomplete; official measurement was not started."
          fi
        fi
      fi

      if [[ "$execution_status" == "failed" && -z "$reason" ]]; then
        reason=${measurement_error:-$warmup_error}
      fi
      if [[ "$MODE" == "official" ]]; then
        protocol_validity=invalid
        protocol_checks_ready=true
        [[ "$observer_cpu_check" == "passed" ]] || {
          protocol_checks_ready=false
          reason="${reason:+$reason; }Observer CPU verification is pending."
        }
        [[ "$target_isolation_check" == "passed" ]] || {
          protocol_checks_ready=false
          reason="${reason:+$reason; }Target-isolation verification is pending."
        }
        [[ "$resource_limits_check" == "passed" ]] || {
          protocol_checks_ready=false
          reason="${reason:+$reason; }Resource-limit verification is pending."
        }
        [[ "$no_restart_oom_check" == "passed" ]] || {
          protocol_checks_ready=false
          reason="${reason:+$reason; }Restart/OOM verification is pending."
        }
        if [[ "$prometheus_status" != "collected" ]]; then
          protocol_checks_ready=false
          reason="${reason:+$reason; }Prometheus extraction remains pending infrastructure integration."
        fi

        measurement_prerequisites_met=false
        if [[ "$execution_status" == "successful" && "$request_status" == "successful" ]]; then
          if [[ "$EXPERIMENT_MODE" == "steady_state" && "$warmup_status" == "successful" ]]; then
            measurement_prerequisites_met=true
          elif [[ "$EXPERIMENT_MODE" == "cold_start" ]] &&
               [[ "$(jq -r '.status // "not_successful"' <<< "$cold_result_json")" == "successful" ]]; then
            measurement_prerequisites_met=true
          fi
        fi
        if [[ "$protocol_checks_ready" == "true" &&
              "$measurement_prerequisites_met" == "true" ]]; then
          protocol_validity=valid
        fi
      else
        protocol_validity=provisional
      fi

      if [[ "$execution_status" == "not_started" ]]; then
        status=invalid
      elif [[ "$warmup_status" == "failed" ]]; then
        status=invalid
      elif [[ "$execution_status" == "failed" ]]; then
        status=failed
      elif [[ "$request_status" == "failed" ]]; then
        status=failed
        [[ -n "$reason" ]] || reason=$measurement_error
      elif [[ "$MODE" == "official" && "$protocol_validity" != "valid" ]]; then
        status=invalid
      else
        status=successful
        if [[ "$MODE" == "pilot" ]]; then
          reason="Technically successful pilot; protocol validity remains provisional."
        fi
      fi
      write_manifest "$manifest"
      campaign_manifest_paths+=("$manifest")
      if [[ "$status" != "successful" ]]; then
        echo "Run $run marked $status: $reason" >&2
      fi
      run_index=$((run_index + 1))
      if [[ "$EXPERIMENT_MODE" == "steady_state" &&
            "$INTER_RUN_PAUSE_SECONDS" != "0" ]] &&
         (( run_index < ${#runs[@]} )); then
        sleep "$INTER_RUN_PAUSE_SECONDS"
      fi
    done
  done

  python3 - "$ENV_NAME" "$profile" "$MODE" "$EXPERIMENT_MODE" "$REPS" \
    "$expected_runs_per_repetition" "$summary_file" "${campaign_manifest_paths[@]}" <<'PY'
import json
import sys

env, profile, mode, experiment_mode, planned_text, expected_text, output, *paths = sys.argv[1:]
planned_repetitions = int(planned_text)
expected_runs = int(expected_text)
if not paths:
    raise SystemExit("No run manifests were written; cannot summarize repetitions.")

records = []
for path in paths:
    try:
        with open(path, encoding="utf-8") as source:
            manifest = json.load(source)
    except (OSError, json.JSONDecodeError) as exc:
        raise SystemExit(f"Cannot read run manifest {path}: {exc}")
    if not isinstance(manifest, dict):
        raise SystemExit(f"Run manifest is not a JSON object: {path}")
    records.append(manifest)

by_repetition = {number: [] for number in range(1, planned_repetitions + 1)}
for manifest in records:
    repetition = manifest.get("repetition")
    if type(repetition) is not int or repetition not in by_repetition:
        raise SystemExit("A run manifest has an invalid repetition number.")
    if manifest.get("env") != env or manifest.get("profile") != profile:
        raise SystemExit("A run manifest does not match the campaign environment/profile.")
    by_repetition[repetition].append(manifest)

def run_executed(manifest):
    return manifest.get("execution_started") is True

def run_valid(manifest):
    return (
        manifest.get("status") == "successful"
        and manifest.get("execution_status") == "successful"
        and manifest.get("request_status") == "successful"
        and manifest.get("protocol_validity") == "valid"
    )

repetitions = []
for number, group in by_repetition.items():
    executed_runs = sum(run_executed(manifest) for manifest in group)
    valid_runs = sum(run_valid(manifest) for manifest in group)
    repetition_valid = (
        len(group) == expected_runs
        and all(run_valid(manifest) for manifest in group)
    )
    repetitions.append({
        "repetition": number,
        "planned_runs": expected_runs,
        "recorded_runs": len(group),
        "executed_runs": executed_runs,
        "valid_runs": valid_runs,
        "status": (
            "valid" if repetition_valid
            else "executed_not_valid" if executed_runs
            else "not_executed"
        ),
        "runs": [
            {
                "users": manifest.get("users"),
                "status": manifest.get("status"),
                "execution_status": manifest.get("execution_status"),
                "request_status": manifest.get("request_status"),
                "protocol_validity": manifest.get("protocol_validity"),
                "status_reason": manifest.get("status_reason"),
            }
            for manifest in group
        ],
    })

summary = {
    "env": env,
    "profile": profile,
    "mode": mode,
    "experiment_mode": experiment_mode,
    "planned_repetitions": planned_repetitions,
    "executed_repetitions": sum(
        repetition["executed_runs"] > 0 for repetition in repetitions
    ),
    "valid_repetitions": sum(
        repetition["status"] == "valid" for repetition in repetitions
    ),
    "runs_planned": planned_repetitions * expected_runs,
    "runs_recorded": len(records),
    "runs_executed": sum(run_executed(manifest) for manifest in records),
    "valid_runs": sum(run_valid(manifest) for manifest in records),
    "automatic_retries": 0,
    "validity_rule": (
        "A repetition is counted valid only when all its planned run manifests "
        "are present and each run is successful with protocol_validity=valid. "
        "This is an explicit reporting aggregation rule, not a scientific threshold."
    ),
    "repetitions": repetitions,
}
with open(output, "w", encoding="utf-8") as target:
    json.dump(summary, target, indent=2)
PY
done
