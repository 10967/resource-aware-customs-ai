
# G7 - Benchmarking and Performance Analysis

## 1. Objective

This module evaluates the performance of the Customs Risk Analysis API under different infrastructure resource allocations and workload levels.

The benchmark compares response time, throughput, error rate, CPU consumption, and memory usage.

## 2. Experimental design

### Resource configurations

| Configuration | CPU | RAM |
|---|---:|---:|
| C1 | 1 vCPU | 2 GB |
| C2 | 2 vCPU | 2 GB |
| C3 | 1 vCPU | 4 GB |
| C4 | 2 vCPU | 4 GB |

### Workload levels

| Level | Concurrent users |
|---|---:|
| Low | 10 |
| Medium | 50 |
| High | 100 |

Each configuration-workload combination is repeated three times.

Main campaign: 4 × 3 × 3 = 36 runs per request mode.

The final duration and warm-up period will be determined during the pilot.

## 3. Project structure

```text
benchmark/
├── locust/
│   └── locustfile.py
├── analysis/
│   └── analyze_results.py
├── results/
│   ├── raw/
│   └── processed/
├── reports/
├── requirements.txt
└── README.md
```

## 4. Environment setup

Activate the virtual environment:

```powershell
.\.venv\Scripts\Activate.ps1
```

Install dependencies:

```powershell
pip install -r requirements.txt
```

## 5. Locust benchmark

The Locust script targets the individual prediction endpoint:

`POST /predict`

The request payload must be provided by the backend/ML team and must match the integrated model input schema. The payload file may contain one JSON object or a JSON array of objects. The benchmark never defines or copies the real API payload.
The definitive payload location was referenced by the project guides as under `infrastructure/payloads/`, but that directory is not a confirmed dependency of this local checkout. It must be selected with `PAYLOAD_FILE`; no payload is supplied or assumed by this module. The final path and schema are pending backend/ML confirmation after the latest team changes are retrieved.

Set the API address:

```powershell
$env:API_HOST="http://127.0.0.1:8000"
```

Locust configuration variables:

| Variable | Default | Purpose |
|---|---|---|
| `API_HOST` | `http://127.0.0.1:8000` | Active target host |
| `PREDICT_PATH` | `/predict` | Prediction route |
| `PAYLOAD_FILE` | Required; no default payload is included | Path to a backend/ML-approved JSON object or non-empty array of objects; final location remains pending team integration |
| `EXPECTED_STATUS_CODE` | `200` | Accepted prediction status |
| `STRICT_RESPONSE_VALIDATION` | `0` | Enable field validation only after the real contract is approved |
| `WAIT_MIN_SECONDS` / `WAIT_MAX_SECONDS` | `0.1` / `0.5` | Inter-request delay bounds |
| `OFFICIAL_CAMPAIGN` | `0` | Set to `1` only when running an official campaign; this requires strict validation |
| `API_CONTRACT_CONFIRMED` | `0` | Set to `1` only after backend/ML confirms the payload and response contract |
| `PAYLOAD_ORDER` | `deterministic` | `deterministic` traverses the payload file as listed; `random` shuffles it |
| `PAYLOAD_SEED` | `0` | Integer seed used by deterministic random payload ordering |
| `PAYLOAD_COVERAGE_FILE`, `PAYLOAD_COVERAGE_RUN_ID` | Set internally by campaign script | Per-run coverage destination and unique run token; do not reuse manually |
| `WARMUP_C1` | `60` seconds | C1 accepts `60`, `90`, or `120`; the pilot has not selected a final value |
| `WARMUP_C2`, `WARMUP_C3`, `WARMUP_C4` | `60` seconds each | Independent configurable warm-up duration per profile |
| `WARMUP_AZURE` | `60` seconds | Configurable Azure warm-up duration |
| `OBSERVATION_WINDOW_SECONDS` | `30` | Window used only to organize latency and throughput observations |
| `STABILITY_TOLERANCE` | unset | Pilot/team-defined tolerance; no scientific threshold is invented |
| `CONSECUTIVE_STABILITY_WINDOWS` | unset | Pilot/team-defined consecutive-window count |
| `EXPERIMENT_MODE` | `steady_state` | `steady_state` or `cold_start`; cold-start runs require interactive per-repetition reset confirmation |
| `COLD_START_HEALTH_TIMEOUT` | `900` seconds | Maximum wait for the target to become available after manual reset |
| `COLD_START_POLL_INTERVAL` | `1` second | Interval between cold-start readiness requests |

Campaign-only inputs:

| Variable | Default/requirement | Purpose |
|---|---|---|
| `MODE` | `pilot` | `pilot` or `official`; pilot results remain provisional |
| `ENV_NAME` | Required | `docker`, `vm`, or `azure` |
| `HOST` | Required | Confirmed API base URL |
| `PROFILES` / `PROFILE` | Required | Confirmed local profile list, or one Azure resource configuration |
| `LOAD_LEVELS` | `10 50 100` | Positive, unique user counts; configurable and not pilot-final |
| `MEASURE` / `SPAWN` | Required for steady state | Pilot-confirmed Locust duration and positive spawn rate |
| `REPS` | `3` | Positive; official local campaigns require at least three, Azure uses exactly three |
| `LOAD_ORDER_SEED` | Random per repetition | Optional non-negative seed; actual seed and shuffled user order are recorded |
| `INTER_RUN_PAUSE_SECONDS` | `60` | Configurable pause between steady-state runs; not a pilot-confirmed protocol value |
| `OBSERVER_CPU_CHECK` | `pending_infrastructure_config` | Set to `passed` only after external evidence is checked |
| `TARGET_ISOLATION_CHECK`, `RESOURCE_LIMITS_CHECK`, `NO_RESTART_OOM_CHECK` | `pending` | External protocol checks; set to `passed` only with evidence |
| `MODEL_FILE` | `models/model.joblib` | Optional model path hashed when the file is available |
| `EXTRA` | Empty | Optional additional Locust CLI arguments for steady-state runs |

The optional strict response variables remain available only for an approved contract:
`RESPONSE_RISK_CLASS_FIELD`, `RESPONSE_RISK_PROBABILITY_FIELD`, and
`RESPONSE_INFERENCE_TIME_FIELD`. Their default names describe the mock/API response
shown in project documentation and must not be treated as backend-confirmed contract
fields. Strict validation is not enabled by default.

There are two explicit benchmark modes:

- **Pilot, provisional:** `STRICT_RESPONSE_VALIDATION=0` or `MODE=pilot`. It may be
  used to verify Locust and the infrastructure pipeline, but it is not an official
  campaign and must not produce reported AI performance results.
- **Official campaign:** `MODE=official`. The campaign script sets
  `OFFICIAL_CAMPAIGN=1` and `STRICT_RESPONSE_VALIDATION=1`; the script also requires
  `API_CONTRACT_CONFIRMED=1`. Locust refuses to start if strict validation or contract
  confirmation is not active. The contract names and payload file must first be
  confirmed by the backend/ML team.

Run Locust with 10 users (replace the placeholder with a real, approved payload path):

```powershell
$env:PAYLOAD_FILE="C:\confirmed\path\payloads.json"
locust -f locust\locustfile.py --headless -u 10 -r 2 -t 5m --csv results\raw\C1-Low-R1
```

The command above is an example for a future pilot or benchmark run. It must only be executed after the real API and valid payload are available.

For a steady-state campaign, use `benchmark/run_campaign.sh` from Git Bash after a real approved payload
and pilot settings are available. `MEASURE` and `SPAWN` are required inputs; they have no
assumed final values. The script writes separate warm-up and measurement CSVs, per-run
coverage reports, observations, and `*_manifest.json` files under `benchmark/results/raw/`.
Load levels are shuffled per repetition using a recorded seed and order. The manifest includes
the environment, profile, repetition, users, commit, model SHA-256 when available, timestamps,
request/execution/protocol statuses, and precise reasons.
It does not assume an Azure VM size, IP address, payload, or exporter configuration.

Example environment variables (values must be pilot-confirmed):

```bash
export MODE=official
export API_CONTRACT_CONFIRMED=1  # only after team approval
export ENV_NAME=docker
export PROFILES="C1 C2"       # only confirmed local profiles
export HOST="http://<confirmed-target>:8000"
export WARMUP_C1=60
export WARMUP_C2=60
export WARMUP_C3=60
export WARMUP_C4=60
export MEASURE="<pilot-duration>"
export SPAWN="<pilot-spawn-rate>"
export REPS=3
export PAYLOAD_FILE="/confirmed/path/to/backend-approved-payloads.json"
./benchmark/run_campaign.sh
```

`MODE`, `HOST`, and `PAYLOAD_FILE` are required; `MEASURE` and `SPAWN` are required for
steady-state only. Replace the quoted placeholders before running. `LOAD_LEVELS` defaults
to `10 50 100`, but these are configurable examples, not final pilot values. Docker/VM accept explicitly listed C1-C4 profiles;
this does not assert that every profile is deployed. Azure uses one configured `PROFILE`,
three load levels, and exactly three repetitions. `LOAD_ORDER_SEED` may be set to make the randomized per-repetition load order reproducible.

For Azure, set `ENV_NAME=azure`, `PROFILE=<confirmed-configuration>`, and
`LOAD_LEVELS="10 50 100"` only after the Azure resource configuration is confirmed.
The script does not provide an Azure SKU. Docker/VM use `PROFILES` and default to no
profiles unless explicitly supplied. Azure steady-state uses one configurable `PROFILE`,
3 levels of load, and exactly 3 repetitions. Cold-start runs use one first prediction per
repetition without a load-level matrix. `LOAD_LEVELS` is configurable and must
not be treated as final until the pilot is complete.

Warm-up and measurement Locust runs are controlled by the profile-specific warm-up
variables, `MEASURE`, and `SPAWN`. The general project guide says warm-up is at least
60 s and suggests 5 min measurements, while the PC2 observer guide gives a 10-minute
pilot example. These are calibration examples, not final values. The team must record
the pilot decision.

### Warm-up payload coverage

The warm-up uses the required `PAYLOAD_FILE`. No payload is supplied by this repository,
and the final path/schema must be confirmed after the backend/ML changes are retrieved.
The campaign rejects missing files, empty arrays, and arrays containing non-object entries.
Locust rotates through each selected payload individually; it does not call a batch endpoint.
`PAYLOAD_ORDER`
may use the file order or a seed-based random permutation:

```bash
export PAYLOAD_ORDER=deterministic
export PAYLOAD_SEED=0
export PAYLOAD_FILE=/confirmed/path/to/payloads.json
```

Locust records a unique run ID, selected payload indices, actual `/predict` requests sent,
successful `/predict` responses, and per-index errors to
`*_warmup_payload_coverage.json`. `/health` is never counted as payload coverage. Only
successful `/predict` calls satisfy coverage. Before every run, the script deletes the old
coverage file and checks the new run ID and generation timestamp. A missing, malformed,
stale, or incomplete coverage file makes the run invalid; official measurement does not
start unless every selected payload has at least one successful prediction.

### Cold start and steady state

Cold-start runs are a separate, one-prediction-per-repetition experiment:

```bash
EXPERIMENT_MODE=cold_start ./benchmark/run_campaign.sh
```

The script never restarts or stops a service automatically. It requires an interactive
`RESET_CONFIRMED` entry for every repetition after the operator has performed and verified
a controlled reset. The probe records successful 2xx health/readiness attempts and the
latency/status of the first prediction separately in `*_cold_start.json`; it does not run
a warm-up or Locust load phase. It sends the first payload object (index 0 for an array),
individually, not as a batch. Cold-start outputs and manifests are stored in a separate directory and
excluded from steady-state CSVs/observations. The required reset procedure and service
startup semantics must be confirmed with the infrastructure/backend team before this
experiment can be considered scientifically valid.

Steady-state runs use `EXPERIMENT_MODE=steady_state`. A steady-state run requires a
successful warm-up and is kept in a separate result directory from cold-start runs.

### Pilot observation windows

The script creates 30-second observations by default through
`OBSERVATION_WINDOW_SECONDS`. Each observation records Locust latency and throughput
fields. `STABILITY_TOLERANCE` and `CONSECUTIVE_STABILITY_WINDOWS` are recorded only
as pilot decisions; the script does not infer convergence or declare a scientific
stability threshold. The generated `${run}_observations.json` also marks stability
as `not_scientifically_decided`.

Prometheus extraction is not implemented because targets and queries depend on the
team's unretrieved infrastructure configuration. Every manifest records
`pending_infrastructure_config` and the measurement window, with warm-up explicitly
excluded. No Prometheus metrics are claimed as collected. Observer CPU, target isolation,
resource-limit, and restart/OOM checks are recorded separately. An official run is never
marked valid while a mandatory check is pending; with Prometheus integration still absent,
official runs remain `invalid` even if Locust and response validation succeed.

The manifest distinguishes request success, technical execution success, and protocol
validity. Pilot runs are marked `provisional` and cannot represent official results.
Overall status is `successful`, `failed`, or `invalid`, with a `status_reason`. Official
campaigns require a confirmed API contract and at least three repetitions locally; Azure
steady-state requires three configured load levels and exactly three repetitions.
The variables `OBSERVER_CPU_CHECK`, `TARGET_ISOLATION_CHECK`, `RESOURCE_LIMITS_CHECK`, and
`NO_RESTART_OOM_CHECK` may be set to `passed` only after the corresponding external evidence
is checked; otherwise they remain pending. The script does not collect PC2 CPU metrics itself.

The campaign script requires Bash, `curl`, `git`, `jq`, `sha256sum`, `python3`, `locust`,
and common system utilities `awk`, `tail`, `sleep`, `rm`, `mkdir`, `cat`, and `dirname`. Python performs
seeded shuffling; `shuf` is not required. On Windows, run from Git Bash (or another
compatible Bash) and verify that each command is actually available; Git for Windows
does not guarantee that `jq`, Python, or Locust are installed. PowerShell can set
environment variables but does not execute this Bash script directly. On Ubuntu, install
the missing system commands and Python/Locust environment before use.

The campaign script distinguishes warm-up and measurement windows in each manifest:

```text
warmup.start/end/status/error
measurement.start/end/status/error/failure_count
```

Warm-up timestamps are captured separately and no warm-up CSV is mixed into the
measurement CSV. The script does not currently call Prometheus; Prometheus queries
and scrape/exporter configuration remain pending and must use the measurement
timestamps only after they are confirmed.

## 6. Performance metrics

- Mean response time
- P95 and P99 latency
- Successful throughput (requests/second)
- Error rate
- CPU utilization
- Memory consumption
- CPU throttling
- Successful requests per allocated vCPU

These infrastructure/observer metrics are not collected by the current local benchmark
script; their targets and queries remain pending the team's Prometheus integration.

## 7. Results and reproducibility

Raw Locust exports are stored in `results/raw/`.

Processed data and analysis outputs are stored in `results/processed/`.

Each run must be associated with its configuration, workload, repetition, API version, model version, and measurement interval.

No mock API measurements will be reported as final AI inference performance.

## 8. Current status

- [x] Benchmark directory created
- [x] Python virtual environment configured
- [x] Locust installed
- [x] Initial Locust script created and recognized
- [ ] Integrated model and valid prediction payload
- [ ] Pilot execution
- [ ] Official benchmark campaign
- [ ] Results analysis and report
