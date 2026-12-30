# Infrastructure — Resource-Aware AI for Customs Risk Analysis (G7)

## 1. What this provides

A reproducible Docker Compose environment that runs the customs risk API under
four fixed resource configurations (C1–C4), and measures it with cAdvisor,
Prometheus and a provisioned Grafana dashboard. One command deploys a
configuration and checks that the limits and the monitoring are effective.

```
                 Locust (host)  ──HTTP──►  ai-service :8000   (FastAPI + Uvicorn, 2 workers)
                                             │  limits: cpus / cpuset / mem_limit (C1–C4)
                                             │  /metrics (prometheus_client, multiprocess)
   cAdvisor :8080 ── container CPU/RAM ──┐   │
                                         ▼   ▼
                                   Prometheus :9090  (scrape every 5 s)
                                         │
                                   Grafana :3000     (dashboard "Customs Risk AI - Infrastructure")

   Network "backend" (bridge). ai-service on cores 0 / 0,1 — monitoring pinned to cores 2,3.
```

> Two images can run as `ai-service`, selected with `SERVICE_IMAGE`:
> - `mock` (**default**, `mock-api/`): simulates CPU work and returns random
>   predictions (every response carries `"mock": true`);
> - `real`: the backend `api/` with the trained model `models/model.joblib`.
>   Required for measurements (see [§10](#10-the-real-api-and-model)).

Three ways to run it:

| Mode | Service PC | Observer | Section |
|---|---|---|---|
| Single machine (development) | `./scripts/deploy.sh C1` — API + cAdvisor + Prometheus + Grafana | — | §3 |
| Two machines, container arm | `MONITORING=none ./scripts/deploy.sh C1` — API + cAdvisor | `observer/` with `ARM=container` | §13 |
| Two machines, VM arm | Ubuntu VM with `vm/` (API + node_exporter + process-exporter) | `observer/` with `ARM=vm` | §14 |

Never run both arms at the same time on a service PC.

## 2. Prerequisites

| Item | Requirement | Check |
|---|---|---|
| Docker Engine | 29.x (tested with 29.1.3) | `docker version --format 'Engine {{.Server.Version}}'` |
| Docker Compose | v2 (tested with 2.40.3) | `docker compose version --short` |
| Docker VM resources | **at least 4 CPU and 8 GB** (C3/C4 give 4 GB to the API alone) | `docker info --format '{{.NCPU}} CPUs, {{.MemTotal}} bytes'` |
| Free ports | 8000, 8080, 9090, 3000 (or see [§9](#9-custom-ports)) | `docker ps` and, on Windows, `Get-NetTCPConnection -LocalPort 9090 -State Listen` |
| Shell | bash (Linux, macOS, or Git Bash on Windows) | |

**Before measuring**, stop unrelated containers (`docker stop <name>`) and
heavy background services: they share the same Docker VM and CPU cores, and
would distort the results.

All commands below are run from the `infrastructure/` folder.

## 3. Quick start

```bash
cd infrastructure
cp .env.example .env        # once: set GRAFANA_ADMIN_PASSWORD (.env is never committed)
./scripts/deploy.sh C1
```

`deploy.sh` builds and starts the stack, waits for `/health`, compares the
effective limits with `configs/c1.env`, and checks that every Prometheus target
is up. It ends with:

```
>> Limits match configs/c1.env
>> All 2 Prometheus targets are up
>> Configuration C1 deployed (image: mock, monitoring: local)
```

Both images are built from the **repository root** (`compose.images.yml`):
`infrastructure/Dockerfile` for the mock, `infrastructure/Dockerfile.real` for
the real API; each has its own ignore rules (`<Dockerfile>.dockerignore`).

The Grafana password of `.env` is applied only when the `grafana-data` volume
is created: a volume created before this change keeps `admin` / `admin`.

If it exits with an error, nothing should be measured (see [§11](#11-troubleshooting)).
Manual checks:

```bash
curl http://localhost:8000/health          # {"status":"ok"}
./scripts/check_targets.sh                  # ai-service up, cadvisor up
docker compose ps                           # 4 containers Up
```

Stop everything (volumes are kept): `docker compose down`

## 4. Resource configurations

| Config | vCPU (`cpus`) | RAM (`mem_limit`) | Swap | cpuset | Uvicorn workers |
|---|---|---|---|---|---|
| C1 | 1 | 2 GB | none | `0` | 2 |
| C2 | 2 | 2 GB | none | `0,1` | 2 |
| C3 | 1 | 4 GB | none | `0` | 2 |
| C4 | 2 | 4 GB | none | `0,1` | 2 |

Values live in `configs/c1.env` … `configs/c4.env`. `memswap_limit` is always
equal to `mem_limit`, so the container cannot swap. The monitoring containers
(cAdvisor, Prometheus, Grafana) are pinned to cores `2,3` and limited to
0.5 CPU each, so they do not compete with the API's cores.

Switch configuration (the API container is recreated, monitoring keeps running):

```bash
./scripts/deploy.sh C3
```

## 5. Endpoints and URLs

| Service | URL | Notes |
|---|---|---|
| API | http://localhost:8000 | `POST /predict` (JSON below), interactive docs at `/docs` |
| Health | http://localhost:8000/health | mock: `{"status":"ok"}`; real: `{"status":"healthy",...,"model_status":"loaded"}` |
| API metrics | http://localhost:8000/metrics/ | Prometheus format (aggregated over all workers, mock and real) |
| Prometheus | http://localhost:9090 | targets page: http://localhost:9090/targets |
| Grafana | http://localhost:3000 | login `admin`, password from `infrastructure/.env` (single machine) or `observer/.env`. Dashboard: http://localhost:3000/d/customs-risk-infra |
| cAdvisor | http://localhost:8080/containers/ | raw container metrics |

Example requests (payload files in `payloads/`):

```bash
# mock (flat JSON)
curl -X POST http://localhost:8000/predict -H "Content-Type: application/json" \
  --data-binary @payloads/mock.json
# {"risk_class":0,"risk_probability":0.302,"inference_time_ms":11.83,"mock":true}

# real API: {"sample_id": ..., "input_data": {16 features}}
curl -X POST http://localhost:8000/predict -H "Content-Type: application/json" \
  --data-binary @payloads/real.validation.json
# {"sample_id":"VALIDATION-MEDIAN-MODE","risk_class":0,"risk_probability":0.2266...,"inference_time_ms":28.3}
```

## 6. Running a benchmark

One measurement run, for one configuration:

1. **Deploy** the configuration (once per configuration):
   `./scripts/deploy.sh C1`
2. **Reset** the API (before every repetition): `./scripts/reset.sh`
   — restarts ai-service only, so counters start from 0 and memory is fresh;
   the limits are unchanged.
3. **Warm-up: 60 s** at the target load. Do not use these 60 s in the
   analysis: all rates are computed over a 30 s window, and the first requests
   after a restart are slower.
4. **Run Locust** against `http://localhost:8000` for the measurement period
   (for example 5 min). Locust and its locustfile are provided by the
   benchmarking team, e.g.
   `locust -f locustfile.py --headless --host http://localhost:8000 -u 20 -r 5 -t 5m --csv results/C1_run1`
5. **Collect**, for the measurement window (start/end as Unix timestamps):
   - the Locust CSV files (client-side latency, throughput, failures);
   - the server-side series from Prometheus, for example (GNU `date`, i.e.
     Linux or Git Bash):
     ```bash
     mkdir -p results
     START=$(date -u -d '-5 min' +%s); END=$(date -u +%s)
     curl -s http://localhost:9090/api/v1/query_range \
       --data-urlencode 'query=sum(rate(inference_duration_seconds_count{job="ai-service"}[30s]))' \
       --data-urlencode "start=$START" --data-urlencode "end=$END" \
       --data-urlencode 'step=5s' -o results/C1_run1_rps.json
     ```
     (use the queries of [§7](#7-metrics-reference); run-level aggregates such
     as mean CPU or P95 over the whole run are in [HANDOVER.md](HANDOVER.md));
     optionally a screenshot of the Grafana dashboard;
   - optionally `./scripts/collect_stats.sh` running during the test.
6. **Next repetition**: back to step 2 (`reset.sh`). Then the next
   configuration: back to step 1.

Keep the same load profile, duration and number of repetitions (at least 3)
for every configuration.

## 7. Metrics reference

Sources: cAdvisor (container CPU/memory, from the cgroups) and the API's
`/metrics` endpoint. Prometheus scrapes both **every 5 s**; cAdvisor refreshes
its values every 5 s.

| Metric | Query (below) | Unit | How it is measured |
|---|---|---|---|
| Active configuration | Q0 | label | `experiment.config` label of the newest ai-service container (cAdvisor) |
| CPU usage | Q1 | cores | cgroup CPU time of the container, per second over 30 s (cAdvisor) |
| CPU limit | Q2 | cores | CFS quota / period of the container (cAdvisor) |
| Memory working set | Q3 | bytes | cgroup working set — what the OOM killer looks at (cAdvisor) |
| Memory limit | Q4 | bytes | `mem_limit` of the container (cAdvisor) |
| Workload | Q5 | req/s | predictions per second, over 30 s (API histogram count) |
| Inference latency P50 / P95 / P99 | Q6 | ms | server-side duration of the prediction code, quantiles of the `inference_duration_seconds` histogram over 30 s (API) |
| CPU throttling | Q7 | ratio 0–1 | share of CFS periods in which the container hit its quota (cAdvisor) |

These are exactly the queries of the Grafana dashboard. `$config` is the
dashboard variable: replace it with `C1`…`C4`, or `.*` for any configuration.
Every query keeps only the **current** ai-service container (the one with the
newest start time), so values are never doubled by the series of a container
that was just replaced. `arm!="vm"` keeps the VM requests out of the container
panels, and also matches the single-machine mode, which has no `arm` label.

```promql
# Q0 — Active configuration (label container_label_experiment_config)
topk(1, container_start_time_seconds{name="ai-service"})

# Q1 — CPU usage (cores)
rate(container_cpu_usage_seconds_total{name="ai-service"}[30s]) and on(id) (topk(1, container_start_time_seconds{name="ai-service"}) and on(id) container_start_time_seconds{name="ai-service",container_label_experiment_config=~"$config"})

# Q2 — CPU limit (cores)
container_spec_cpu_quota{name="ai-service"} / container_spec_cpu_period{name="ai-service"} and on(id) (topk(1, container_start_time_seconds{name="ai-service"}) and on(id) container_start_time_seconds{name="ai-service",container_label_experiment_config=~"$config"})

# Q3 — Memory working set (bytes)
container_memory_working_set_bytes{name="ai-service"} and on(id) (topk(1, container_start_time_seconds{name="ai-service"}) and on(id) container_start_time_seconds{name="ai-service",container_label_experiment_config=~"$config"})

# Q4 — Memory limit (bytes)
container_spec_memory_limit_bytes{name="ai-service"} and on(id) (topk(1, container_start_time_seconds{name="ai-service"}) and on(id) container_start_time_seconds{name="ai-service",container_label_experiment_config=~"$config"})

# Q5 — Workload (requests / s)
sum(rate(inference_duration_seconds_count{job="ai-service",arm!="vm"}[30s])) and on() (topk(1, container_start_time_seconds{name="ai-service"}) and on(id) container_start_time_seconds{name="ai-service",container_label_experiment_config=~"$config"})

# Q6 — Inference latency (ms): P50 shown, use 0.95 and 0.99 for P95 / P99
1000 * histogram_quantile(0.50, sum by (le) (rate(inference_duration_seconds_bucket{job="ai-service",arm!="vm"}[30s]))) and on() (topk(1, container_start_time_seconds{name="ai-service"}) and on(id) container_start_time_seconds{name="ai-service",container_label_experiment_config=~"$config"})

# Q7 — CPU throttling (ratio)
rate(container_cpu_cfs_throttled_periods_total{name="ai-service"}[30s]) / rate(container_cpu_cfs_periods_total{name="ai-service"}[30s]) and on(id) (topk(1, container_start_time_seconds{name="ai-service"}) and on(id) container_start_time_seconds{name="ai-service",container_label_experiment_config=~"$config"})
```

Allocated, consumed, working set, peak (do not mix them in the analysis):

| Term | Container arm | VM arm |
|---|---|---|
| **Allocated** (ceiling of the profile) | Q2 (cores), Q4 (bytes) | vCPU and static RAM set in the hypervisor; `node_memory_MemTotal_bytes` is a little lower (kernel) |
| **Consumed CPU** | Q1 | `namedprocess_namegroup_cpu_seconds_total` (service only) |
| **Memory in use** | Q3, working set: cgroup usage minus inactive page cache | service: resident memory of the processes; whole guest: `MemTotal - MemAvailable` |
| **Peak** | `max_over_time` of Q3 over the run ([HANDOVER.md](HANDOVER.md)) | `max_over_time` of the same VM series |

The working set and the resident memory are not the same quantity: the first
includes active page cache and kernel memory of the cgroup, the second counts
the pages shared by the workers once per process. Name the metric used in every
comparison of the two arms. In the container the limit applies to the service
alone; in the VM the same RAM also holds the guest OS. A peak read from
Prometheus is the highest of the 5 s samples: shorter peaks are missed.

Reading notes:
- In C1–C4 the CPU quota equals the number of cores in the cpuset (1 vCPU on
  core 0, 2 vCPU on cores 0,1), so the container can never exceed its quota and
  **Q7 stays at 0** by construction. CPU saturation shows up as Q1 reaching Q2
  and as rising latency (Q6), not as throttling.
- Q5 and Q6 are computed over 30 s: they react to a load change with up to
  30 s of delay, and are empty or `NaN` when there is no traffic.

### Reading the dashboard

Grafana → dashboard **Customs Risk AI - Infrastructure** (refresh 5 s, last
15 min by default).

- **Top row (stats)**: deployed configuration, current req/s, P95, CPU, RAM.
- **Container panels** (CPU, memory, workload, latency, throttling): legends
  read `C1 - CPU used · 1a2b3c4d5e6f`, i.e. configuration and the 12-character
  container ID (as in `docker ps`); one series per deployment. The variable
  **Configuration** at the top filters them (`All` by default). The dashed red
  lines are the limits of the configuration.
- **Row "VM arm"** (collapsed): data appears only when the observer runs with
  `ARM=vm`. Its queries are VM-only:

```promql
# VM - Service CPU (cores), process-exporter
sum by (config) (rate(namedprocess_namegroup_cpu_seconds_total{groupname="ai-service"}[30s]))
# VM - Service resident memory (MB), process-exporter
sum by (config) (namedprocess_namegroup_memory_bytes{groupname="ai-service",memtype="resident"}) / 1048576
# VM - Guest memory used (MB), node_exporter
(node_memory_MemTotal_bytes - node_memory_MemAvailable_bytes) / 1048576
# VM - Workload (requests / s), API
sum by (config) (rate(inference_duration_seconds_count{job="ai-service",arm="vm"}[30s]))
# VM - Inference latency P95 (ms), API
1000 * histogram_quantile(0.95, sum by (le, config) (rate(inference_duration_seconds_bucket{job="ai-service",arm="vm"}[30s])))
```

In the VM arm the container panels stay empty (there is no container), and in
the container arm the VM row stays empty.

## 8. Scripts reference

All scripts are in `scripts/`, can be run from any directory, and return
`0` on success, `1` on failure.

| Script | Purpose | Usage | Fails (exit 1) when |
|---|---|---|---|
| `deploy.sh` | Build and (re)start the API with a configuration, start the monitoring, then run `verify_limits.sh` and check the monitoring. `SERVICE_IMAGE=mock` (default) or `real`. `MONITORING=local` (default): cAdvisor + Prometheus + Grafana here, all targets checked. `MONITORING=none`: cAdvisor only (Prometheus/Grafana on the observer; local ones stopped), cAdvisor checked | `./scripts/deploy.sh C1\|C2\|C3\|C4`, `SERVICE_IMAGE=real ./scripts/deploy.sh C1`, `MONITORING=none ./scripts/deploy.sh C1` | unknown config, `SERVICE_IMAGE` or `MONITORING` value, `infrastructure/.env` missing, build fails (e.g. model is a Git LFS pointer), a container cannot start (e.g. port in use), `/health` not answering after 60 s (real API: model not loaded), limits mismatch, target not up / cAdvisor not answering |
| `reset.sh` | Restart ai-service only between two runs (counters back to 0, fresh memory, same limits), wait for `/health` (real API: model loaded again), check the monitoring (same `MONITORING` rule as `deploy.sh`) | `./scripts/reset.sh`, `MONITORING=none ./scripts/reset.sh` | API not answering after 60 s, Prometheus/cAdvisor not answering, target not up |
| `contract_check.sh` | Check that an API (mock or real) meets the contract of the infrastructure: `/health` 200 (model loaded if reported), `/metrics` (redirects followed) exposes `inference_duration_seconds`, `/predict` 200 with the payload, then `REQUESTS` (200) concurrent predictions all 200 and `inference_duration_seconds_count` grown by exactly 200 on 10 successive scrapes (counter aggregated over the workers). `MODEL_FILE=<path>` also checks the model file (not a Git LFS pointer, SHA-256 of `docs/versions.md`) | `./scripts/contract_check.sh http://localhost:8000` (mock), `MODEL_FILE=../models/model.joblib ./scripts/contract_check.sh http://localhost:8000 payloads/real.validation.json` | first deviation, with its reason |
| `memory_check.sh` | On **C1** only: moderate load (2 clients, 60 s), max memory of ai-service sampled from cAdvisor every 2 s, OOM events (cAdvisor and cgroup `memory.events`). Output labelled `[MOCK]` on the mock image, `[real API - validation test]` otherwise | `./scripts/memory_check.sh [payload.json]` (default payload chosen from the image) | not C1, OOM event, max working set > 90 % of the limit, a request failed, cAdvisor not answering |
| `verify_limits.sh` | Compare `NanoCpus`, `Memory`, `MemorySwap`, `CpusetCpus` of ai-service with `configs/<config>.env` | `./scripts/verify_limits.sh [C1..C4]` (default: deployed config) | any value differs (`MISMATCH`) |
| `check_targets.sh` | Wait until every Prometheus target is `up`. Prometheus address: `PROM=<url>`, otherwise `http://localhost:${PROM_PORT:-9090}` | `./scripts/check_targets.sh [timeout_s]` (default 60), `PROM=http://localhost:9090 ../scripts/check_targets.sh` on the observer | Prometheus not answering, or a target still not up at timeout |
| `collect_stats.sh` | Append `docker stats` of ai-service to a CSV until stopped (Ctrl+C) | `./scripts/collect_stats.sh results/C1_run1_stats.csv 1` | the CSV cannot be written |

`collect_stats.sh` is an independent cross-check: `docker stats` itself takes
about 2 s, so with an interval of 1 s the effective sampling is ~one line every
3 s. Its `cpu_percent` is relative to one core (100 % = 1 core).

Other scripts: `observer/render_targets.sh`, `observer/check_session.sh` ([§13](#13-two-machines-the-observer)),
`vm/setup_vm.sh`, `vm/vbox_resize.sh`, `vm/hyperv_resize.ps1` ([§14](#14-vm-arm)).

## 9. Custom ports

If a default port is already used on your machine, override it for
`deploy.sh` and `reset.sh` (and `check_targets.sh` with `PROM_PORT`):

```bash
API_PORT=18000 PROM_PORT=19090 ./scripts/deploy.sh C1
API_PORT=18000 PROM_PORT=19090 ./scripts/reset.sh
```

Available variables: `API_PORT` (8000), `PROM_PORT` (9090), `GRAFANA_PORT`
(3000), `CADVISOR_PORT` (8080). Locust must then target the new API port.

## 10. The real API and model

`SERVICE_IMAGE=real` runs the backend `api/` (module `api.app.main:app`) with
`models/model.joblib`, built by `Dockerfile.real` with the same settings as the
mock: `python:3.11-slim`, non-root user, 2 Uvicorn workers,
`PROMETHEUS_MULTIPROC_DIR` emptied at each start, `MODEL_PATH=/app/models/model.joblib`.

```bash
SERVICE_IMAGE=real ./scripts/deploy.sh C1
MODEL_FILE=../models/model.joblib ./scripts/contract_check.sh http://localhost:8000 payloads/real.validation.json
./scripts/memory_check.sh
./scripts/deploy.sh C1          # back to the mock (default)
```

What `Dockerfile.real` adds:
- **Model guard**: the build stops with "Run 'git lfs pull' before 'docker
  build', or copy the verified model from another PC" if
  `models/model.joblib` is a Git LFS pointer or smaller than 1 KB (§15).
- **Run-time dependencies only**: the pinned root `requirements.txt` minus
  `dev-packages.txt` (pytest, httpx, colorama, …), plus
  `runtime-extra-pins.txt` (python-dateutil, pytz, tzdata: required by pandas
  but missing from `requirements.txt`), installed with `--no-deps`, then
  `pip check`. `api/tests/` is not copied.
- **HEALTHCHECK on the model**: the backend's `/health` answers 200 even
  without a model (`"model_status":"unavailable"`), so the container is
  healthy only when `"model_status":"loaded"`; `deploy.sh` and `reset.sh` wait
  for the same condition.

**Status (contract check, 2026-12-30):** `customs-risk-api-real:1.0` with the
C1 limits passes every check, including the counter aggregated over the 2
workers (`inference_duration_seconds_count` = 201 on 10/10 scrapes: 1 + 200
requests). The backend serves `/metrics` in multiprocess mode since `73ad0b5`;
images built from an older `api/` fail this check. Run it again after every
rebuild.

Payloads (`payloads/`):

| File | Use |
|---|---|
| `mock.json` | mock contract (6 flat fields) |
| `real.validation.json` | real contract `{"sample_id", "input_data"}` with the 16 `input_columns` of the model. Each value is the one the model itself learned: training **median** of the numeric imputer (`Tax Rate`, `Net Mass`, `Item Price`, `Year`, `Month`, `Day`) or **most frequent category** of the categorical imputer (other 10 columns). A structurally valid row for tests, not a real declaration |
| `real.template.json` | the 16 columns with `TO_FILL` values, to be replaced by an official example row from the ML team (`contract_check.sh` refuses it as is) |

Categorical codes must be sent with the type learned by the model (integers
for `Office ID`, `Import Type`, `Import Use`, `Payment Type`,
`Mode of Transport`, `HS6 Code`): the encoder ignores unknown values
(`handle_unknown="ignore"`), so a code sent as a string is silently ignored.

Model facts measured on this PC (validation, not results): loads in ~5 s under
Python 3.11 with the `requirements.txt` versions (trained with Python 3.13 and
numpy 2.4.6, no version warning); ~326 MB per worker after loading, ~460 MB
RSS per worker with the libraries; `RandomForestClassifier` with 150 trees and
`n_jobs=-1`. In C1, ai-service used 882 MB (working set) under a moderate load,
with a start-up peak of 1170 MB (cgroup `memory.peak`, page cache included).

## 11. Troubleshooting

| Problem | Fix |
|---|---|
| `ports are not available` / `bind: ... address` | Find the owner of the port (`docker ps`; on Windows `Get-NetTCPConnection -LocalPort 9090 -State Listen`), stop it, or use custom ports ([§9](#9-custom-ports)) |
| `check_targets.sh`: a target is `down` | `docker compose ps` then `docker logs <container>`; redeploy with `./scripts/deploy.sh <config>` |
| `verify_limits.sh`: `MISMATCH` | Redeploy with `./scripts/deploy.sh <config>`; check that the Docker VM has at least 4 CPUs (`docker info`) since cpuset `0,1` / `2,3` must exist |
| Container killed for lack of memory | `docker inspect -f '{{.State.OOMKilled}}' ai-service` returns `true`; it also appears in `container_oom_events_total`. Expected under memory saturation tests; otherwise check the memory working set against the limit |
| Dashboard shows "No data" | Check the `Configuration` variable at the top (select `All` or the deployed config) and that traffic is running (latency is empty without requests) |
| Observer: a target is `down` | From the observer, `curl http://SERVICE_IP:8000/health`; check `SERVICE_IP` in `observer/.env`, the firewall of the service PC (ports 8000, 8080 or 9100, 9256), and that the VM network is bridged/external, not NAT |
| Observer: Prometheus does not start, `prometheus.yml` is a directory | `docker compose up` was run before `./render_targets.sh`: `docker compose down`, delete the `prometheus.yml` directory, render, start again |
| Scripts fail with `$'\r'` | CRLF line endings: `.gitattributes` forces LF for `*.sh`; re-checkout the file |
| `infrastructure/.env is missing` / `required variable GRAFANA_ADMIN_PASSWORD is missing` | `cp .env.example .env` in `infrastructure/`, set the password |
| Grafana refuses the password of `.env` | The `grafana-data` volume was created earlier and keeps its first password (`admin` before this change). Log in with it and change it in Grafana |
| Build of the real image: `models/model.joblib is a Git LFS pointer` | The model was not fetched: copy the verified file from another PC (§15), or `git lfs pull` once if your group's LFS quota allows it |
| `contract_check.sh`: `counter is not aggregated over the Uvicorn workers` | The API's `/metrics` is not in multiprocess mode: the image was built from an `api/` older than `73ad0b5` (§10). Rebuild it; do not measure with this image |
| `/predict` of the real API returns 422 `Missing required features` | The payload lacks some of the 16 `input_columns`: start from `payloads/real.validation.json` |

## 12. Known limitations

- **The default API is a mock**: its predictions are random and its "inference"
  is a synthetic CPU loop. Mock results validate the pipeline only and **must
  not be reported** as results of the project.
- **Single-machine mode**: everything runs in one Docker VM; Locust runs on
  the same machine and consumes CPU outside the containers' limits. Use the
  two-machine mode (§13) for measurements.
- **Monitoring shares the Docker VM** in single-machine mode: it is pinned to
  other cores (2,3) and limited, but memory, disk and the hypervisor are shared.
- **VM arm and two physical machines not validated yet**: the files of `vm/`
  and `observer/` were checked (syntax, `promtool`, `systemd-analyze verify`,
  exporters run against the mock) but not on real PCs and a real VM.
- **Inference latency is server-side**: it covers the prediction code only.
  End-to-end latency (network, queueing, serialization) comes from Locust.
- The latency histogram uses default buckets (5, 10, 25, 50, 75, 100, 250,
  500 ms, …): quantiles are interpolated within these buckets.

## 13. Two machines: the observer

For measurements, the load generator and the monitoring run on a second PC
(the observer), on the same LAN as the service PC. Files: `observer/`.

**Service PC** (container arm): deploy without local Prometheus/Grafana, and
allow inbound ports 8000 (API) and 8080 (cAdvisor) from the observer.

```bash
MONITORING=none ./scripts/deploy.sh C1
```

**Observer PC** (from `infrastructure/observer/`):

```bash
cp .env.example .env        # then edit SERVICE_IP, ARM, CONFIG, GRAFANA_ADMIN_PASSWORD
./render_targets.sh         # generates prometheus.yml (not committed)
docker compose up -d        # Prometheus :9090 + Grafana :3000
PROM=http://localhost:9090 ../scripts/check_targets.sh
./check_session.sh          # declared ARM and CONFIG = what really runs
```

| `.env` key | Meaning |
|---|---|
| `SERVICE_IP` | IP of the service PC (container arm) or of the VM (VM arm) |
| `ARM` | `container` (scrapes :8000 and cAdvisor :8080) or `vm` (scrapes :8000, node_exporter :9100, process-exporter :9256) |
| `CONFIG` | profile deployed on the service: `C1` … `C4` |
| `GRAFANA_ADMIN_PASSWORD` | Grafana `admin` password, applied when the Grafana volume is first created |
| `PROM_PORT`, `GRAFANA_PORT` | ports published on the observer (9090, 3000) |

Every scraped series carries the label `arm="container"` or `arm="vm"`. The
label `config` (`C1` … `C4`) is on:
- the API, node_exporter and process-exporter series: value of `CONFIG`,
  declared in `.env`;
- the cAdvisor series of `ai-service` only: read from the label of the deployed
  container, so it cannot be mis-declared.

`check_session.sh` compares the declared profile with the CPU and memory really
applied, and exits 1 if they differ. Run it before every campaign. It also prints
the number of predictions already made, for information: 0 is not a failure.

cAdvisor exports **every** container of the service PC, other projects included.
Always filter with `name="ai-service"`, as the dashboard does.
`http_request_duration_seconds_count` also counts `/health` and `/metrics/`:
filter it with `endpoint="/predict"`.
The observer's Grafana uses the same provisioning as §7 (datasource
`http://prometheus:9090`, dashboard `customs-risk-infra`).

Switch arm, profile or service IP between sessions: edit `.env`, then

```bash
./render_targets.sh && docker compose restart prometheus
./check_session.sh          # wait ~30 s after the restart
```

(`restart`, not a configuration reload: the rendered file replaces the one
mounted in the container.) For up to 5 min, instant queries can still return the
series of the previous session: filter with `arm` and `config`.

Stop the observer: `docker compose down` (data volumes are kept).

Locust runs on the observer against the service PC, with the benchmarking
team's locustfile (command to be validated with that file), e.g.
`locust -f benchmark/locustfile.py --headless -u 50 -r 5 -t 5m --host http://SERVICE_IP:8000 --csv results/raw/run_C2_u50_r1`.
Keep the observer's own CPU under 80 % during a run, otherwise the run is
invalid. Save CSV files and screenshots under `results/raw/` (not committed).

## 14. VM arm

> Not yet validated on a real VM: the steps below are the procedure to follow.

Same API code, same Python minor version (3.11) and 2 workers as the container
arm. Use Hyper-V (Windows Pro/Education/Enterprise) or VirtualBox (Windows
Home, Linux), the same on both service PCs; stop Docker Desktop first.

The two arms run **one after the other**, never together:

| Step | Container arm | VM arm |
|---|---|---|
| 1. Stop the other arm | shut the VM down | `docker compose stop ai-service cadvisor` (this project only), or quit Docker Desktop, which also stops the containers of **every other project** |
| 2. Apply the profile | `SERVICE_IMAGE=real MONITORING=none ./scripts/deploy.sh C1` | `.\hyperv_resize.ps1 -Cpu 1 -MemGB 2` |
| 3. Check on the service | `./scripts/verify_limits.sh` | `nproc`, `free -m`, `systemctl status g7-ai-real` |
| 4. Observer `.env` | `ARM=container`, `SERVICE_IP=<PC1>`, `CONFIG=C1` | `ARM=vm`, `SERVICE_IP=<VM>`, `CONFIG=C1` |
| 5. Observer | render, restart Prometheus, `check_targets.sh`, `check_session.sh` | same |

1. Create the VM `g7-ai-vm`: Ubuntu Server 22.04 LTS, 25 GB disk, **static
   memory**, network = external switch (Hyper-V) or bridged adapter
   (VirtualBox), not NAT; OpenSSH server; user `g7`.
2. Inside the VM, install Python 3.11 (the installation method is **still
   open**: choose it as a group and record it in `docs/versions.md`). Copy the
   model from the host, never through Git LFS (§15):
   `scp models/model.joblib g7@<vm-ip>:/home/g7/model.joblib`.
   Then run as `g7` (from `infrastructure/vm/`):
   `./setup_vm.sh <git-repository-url> /home/g7/model.joblib [branch]`
   (`SERVICE_IMAGE=real ./setup_vm.sh ...` for the real API).
   It clones with `GIT_LFS_SKIP_SMUDGE=1` (no LFS download), refuses a model
   that is a Git LFS pointer or whose SHA-256 differs from `docs/versions.md`,
   installs the API as the systemd unit `g7-ai` (mock) or `g7-ai-real` (port
   8000), `prometheus-node-exporter` (9100) and process-exporter v0.8.7 (9256,
   checksum verified), then checks the three endpoints.
   `OBSERVER_IP=<ip>` also opens these ports to the observer if `ufw` is active.
   Later updates of the clone: `GIT_LFS_SKIP_SMUDGE=1 git pull`.
3. Resize for a configuration (VM restarted):
   - Hyper-V, administrator PowerShell: `.\hyperv_resize.ps1 -Cpu 2 -MemGB 4` (C4)
   - VirtualBox: `./vbox_resize.sh 2 4` (C4)

   C1: 1 vCPU / 2 GB, C2: 2 / 2, C3: 1 / 4, C4: 2 / 4. Dynamic memory stays off.
4. Inside the VM, check `nproc` and `free -m`; on the observer set `ARM=vm`,
   `SERVICE_IP=<VM IP>` and `CONFIG`, render, start, `check_targets.sh`,
   `check_session.sh`.
5. Guest overhead, per configuration (record the values in `docs/versions.md`):
   `sudo systemctl stop g7-ai; free -m` then
   `sudo systemctl start g7-ai; sleep 30; free -m` (`g7-ai-real` for the real API).

| File | Role |
|---|---|
| `vm/g7-ai.service` | systemd unit of the mock API (multiprocess dir `/run/g7-ai` emptied at each start) |
| `vm/g7-ai-real.service` | systemd unit of the real API (`api.app.main:app`, `MODEL_PATH`), conflicts with `g7-ai` |
| `vm/process-exporter.yml` | groups the Uvicorn process serving port 8000 (and its workers) as `groupname="ai-service"` |
| `vm/setup_vm.sh` | installation inside the VM (exits 1 on any failure) |
| `vm/hyperv_resize.ps1`, `vm/vbox_resize.sh` | apply C1–C4 to the VM |

## 15. Distributing the model (Git LFS)

`models/model.joblib` (265 932 506 bytes, ~266 MB) is stored with **Git LFS**.
The GitHub free LFS bandwidth is **1 GB per month** for the whole repository:
each full download of the model uses ~266 MB of it, so about **3 downloads a
month** exhaust it, after which nobody can fetch LFS content.

Rules:
- Fetch the model through LFS **once** (one PC), then **copy it** to the other
  PCs and VMs: USB key, `scp`, or a shared link. Never run `git lfs pull` on
  every PC.
- In a clone without the model, `models/model.joblib` is a ~130-byte text
  pointer starting with `version https://git-lfs`. Clone with
  `GIT_LFS_SKIP_SMUDGE=1` (as `vm/setup_vm.sh` does) so that a clone or pull
  never downloads it, then copy the real file over the pointer.
- **Check the SHA-256 on every service PC and every VM** before a session; it
  must equal the value recorded in `docs/versions.md`
  (`5454e2fe…f2a6d29`), and record the check in the table there:

  ```bash
  sha256sum models/model.joblib                                     # Linux / Git Bash
  Get-FileHash models\model.joblib -Algorithm SHA256                # PowerShell
  MODEL_FILE=../models/model.joblib ./scripts/contract_check.sh http://localhost:8000 payloads/real.validation.json
  ```

- Safeguards already in place: `Dockerfile.real` refuses to build with a
  pointer; `contract_check.sh` (`MODEL_FILE=`) and `vm/setup_vm.sh` refuse a
  pointer and a file whose SHA-256 differs from `docs/versions.md`.
- If the model changes, the ML team updates the SHA-256 and the size in
  `docs/versions.md` in the same commit.
