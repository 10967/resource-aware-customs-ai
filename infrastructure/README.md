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

> The API currently running is a **mock** (`mock-api/`): it simulates CPU work
> and returns random predictions (every response carries `"mock": true`).
> See [§10](#10-integrating-the-real-api-and-model).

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
./scripts/deploy.sh C1
```

`deploy.sh` builds and starts the stack, waits for `/health`, compares the
effective limits with `configs/c1.env`, and checks that every Prometheus target
is up. It ends with:

```
>> Limits match configs/c1.env
>> All 2 Prometheus targets are up
>> Configuration C1 deployed (monitoring: local)
```

The image is built from the **repository root** (`infrastructure/Dockerfile`,
ignore rules in `infrastructure/Dockerfile.dockerignore`), so that the real
`api/` and `ml/model.joblib` can be copied once they are merged.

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
| Health | http://localhost:8000/health | `{"status":"ok"}` |
| API metrics | http://localhost:8000/metrics/ | Prometheus format, aggregated over all workers |
| Prometheus | http://localhost:9090 | targets page: http://localhost:9090/targets |
| Grafana | http://localhost:3000 | single machine: login `admin` / `admin`; observer: password from `observer/.env`. Dashboard: http://localhost:3000/d/customs-risk-infra |
| cAdvisor | http://localhost:8080/containers/ | raw container metrics |

Example request:

```bash
curl -X POST http://localhost:8000/predict -H "Content-Type: application/json" \
  -d '{"declared_value": 1200.5, "weight": 30, "quantity": 10, "country_origin": "CN", "product_category": "electronics", "previous_anomalies": 1}'
# {"risk_class":0,"risk_probability":0.302,"inference_time_ms":11.83,"mock":true}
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
that was just replaced.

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
sum(rate(inference_duration_seconds_count{job="ai-service"}[30s])) and on() (topk(1, container_start_time_seconds{name="ai-service"}) and on(id) container_start_time_seconds{name="ai-service",container_label_experiment_config=~"$config"})

# Q6 — Inference latency (ms): P50 shown, use 0.95 and 0.99 for P95 / P99
1000 * histogram_quantile(0.50, sum by (le) (rate(inference_duration_seconds_bucket{job="ai-service"}[30s]))) and on() (topk(1, container_start_time_seconds{name="ai-service"}) and on(id) container_start_time_seconds{name="ai-service",container_label_experiment_config=~"$config"})

# Q7 — CPU throttling (ratio)
rate(container_cpu_cfs_throttled_periods_total{name="ai-service"}[30s]) / rate(container_cpu_cfs_periods_total{name="ai-service"}[30s]) and on(id) (topk(1, container_start_time_seconds{name="ai-service"}) and on(id) container_start_time_seconds{name="ai-service",container_label_experiment_config=~"$config"})
```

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
sum(rate(namedprocess_namegroup_cpu_seconds_total{groupname="ai-service"}[30s]))
# VM - Service resident memory (MB), process-exporter
sum(namedprocess_namegroup_memory_bytes{groupname="ai-service",memtype="resident"}) / 1048576
# VM - Guest memory used (MB), node_exporter
(node_memory_MemTotal_bytes - node_memory_MemAvailable_bytes) / 1048576
# VM - Workload (requests / s), API
sum(rate(inference_duration_seconds_count{job="ai-service",arm="vm"}[30s]))
# VM - Inference latency P95 (ms), API
1000 * histogram_quantile(0.95, sum by (le) (rate(inference_duration_seconds_bucket{job="ai-service",arm="vm"}[30s])))
```

In the VM arm the container panels stay empty (there is no container), and in
the container arm the VM row stays empty.

## 8. Scripts reference

All scripts are in `scripts/`, can be run from any directory, and return
`0` on success, `1` on failure.

| Script | Purpose | Usage | Fails (exit 1) when |
|---|---|---|---|
| `deploy.sh` | Build and (re)start the API with a configuration, start the monitoring, then run `verify_limits.sh` and check the monitoring. `MONITORING=local` (default): cAdvisor + Prometheus + Grafana here, all targets checked. `MONITORING=none`: cAdvisor only (Prometheus/Grafana on the observer; local ones stopped), cAdvisor checked | `./scripts/deploy.sh C1\|C2\|C3\|C4`, `MONITORING=none ./scripts/deploy.sh C1` | unknown config or `MONITORING` value, a container cannot start (e.g. port in use), `/health` not answering after 60 s, limits mismatch, target not up / cAdvisor not answering |
| `reset.sh` | Restart ai-service only between two runs (counters back to 0, fresh memory, same limits), wait for `/health`, check the monitoring (same `MONITORING` rule as `deploy.sh`) | `./scripts/reset.sh`, `MONITORING=none ./scripts/reset.sh` | API not answering after 60 s, Prometheus/cAdvisor not answering, target not up |
| `verify_limits.sh` | Compare `NanoCpus`, `Memory`, `MemorySwap`, `CpusetCpus` of ai-service with `configs/<config>.env` | `./scripts/verify_limits.sh [C1..C4]` (default: deployed config) | any value differs (`MISMATCH`) |
| `check_targets.sh` | Wait until every Prometheus target is `up`. Prometheus address: `PROM=<url>`, otherwise `http://localhost:${PROM_PORT:-9090}` | `./scripts/check_targets.sh [timeout_s]` (default 60), `PROM=http://localhost:9090 ../scripts/check_targets.sh` on the observer | Prometheus not answering, or a target still not up at timeout |
| `collect_stats.sh` | Append `docker stats` of ai-service to a CSV until stopped (Ctrl+C) | `./scripts/collect_stats.sh results/C1_run1_stats.csv 1` | the CSV cannot be written |

`collect_stats.sh` is an independent cross-check: `docker stats` itself takes
about 2 s, so with an interval of 1 s the effective sampling is ~one line every
3 s. Its `cpu_percent` is relative to one core (100 % = 1 core).

Other scripts: `observer/render_targets.sh` ([§13](#13-two-machines-the-observer)),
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

## 10. Integrating the real API and model

The infrastructure is ready for the real API; the API team must provide:

| Requirement | Detail |
|---|---|
| Code location | `api/` at the repository root, with `main.py` defining a FastAPI `app` and a pinned `requirements.txt` |
| Model | `ml/model.joblib` at the repository root, loaded once at worker startup (not per request) |
| Port | listen on **8000** inside the container |
| `GET /health` | returns HTTP 200 when the model is loaded (used by the Docker HEALTHCHECK and the scripts) |
| `POST /predict` | same JSON contract as the mock, or the Locust file must be updated |
| `GET /metrics` | `prometheus_client` in **multiprocess mode**: `CollectorRegistry()` + `multiprocess.MultiProcessCollector(registry)` mounted on `/metrics`, as in `mock-api/main.py`. The Dockerfile already sets `PROMETHEUS_MULTIPROC_DIR` and empties it at each start |
| Latency metric | a `Histogram` named `inference_duration_seconds` around the model call only, with buckets suited to the real inference time |
| Workers | fixed number, read from `UVICORN_WORKERS` (2 in every configuration) |

The build context is already the repository root: once delivered, only the
`COPY` lines and the module path of the Dockerfile change (and the
`WorkingDirectory`/`ExecStart` of `vm/g7-ai.service` for the VM arm), then
C1–C4 are re-validated with `deploy.sh`. The current state of the API branch
against this contract is in [HANDOVER.md](HANDOVER.md).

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

## 12. Known limitations

- **The current API is a mock**: its predictions are random and its "inference"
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
cp .env.example .env        # then edit SERVICE_IP, ARM, GRAFANA_ADMIN_PASSWORD
./render_targets.sh         # generates prometheus.yml (not committed)
docker compose up -d        # Prometheus :9090 + Grafana :3000
PROM=http://localhost:9090 ../scripts/check_targets.sh
```

| `.env` key | Meaning |
|---|---|
| `SERVICE_IP` | IP of the service PC (container arm) or of the VM (VM arm) |
| `ARM` | `container` (scrapes :8000 and cAdvisor :8080) or `vm` (scrapes :8000, node_exporter :9100, process-exporter :9256) |
| `GRAFANA_ADMIN_PASSWORD` | Grafana `admin` password, applied when the Grafana volume is first created |
| `PROM_PORT`, `GRAFANA_PORT` | ports published on the observer (9090, 3000) |

Every scraped series carries the label `arm="container"` or `arm="vm"`.
The observer's Grafana uses the same provisioning as §7 (datasource
`http://prometheus:9090`, dashboard `customs-risk-infra`).

Switch arm or service IP between sessions:

```bash
ARM=vm ./render_targets.sh && docker compose restart prometheus
```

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

1. Create the VM `g7-ai-vm`: Ubuntu Server 22.04 LTS, 25 GB disk, **static
   memory**, network = external switch (Hyper-V) or bridged adapter
   (VirtualBox), not NAT; OpenSSH server; user `g7`.
2. Inside the VM, install Python 3.11 (method recorded in `docs/versions.md`),
   then run as `g7`:
   `./setup_vm.sh <git-repository-url> [branch]` (from `infrastructure/vm/`).
   It installs the API as the systemd unit `g7-ai` (port 8000),
   `prometheus-node-exporter` (9100) and process-exporter v0.8.7 (9256,
   checksum verified), then checks the three endpoints.
   `OBSERVER_IP=<ip>` also opens these ports to the observer if `ufw` is active.
3. Resize for a configuration (VM restarted):
   - Hyper-V, administrator PowerShell: `.\hyperv_resize.ps1 -Cpu 2 -MemGB 4` (C4)
   - VirtualBox: `./vbox_resize.sh 2 4` (C4)

   C1: 1 vCPU / 2 GB, C2: 2 / 2, C3: 1 / 4, C4: 2 / 4. Dynamic memory stays off.
4. Inside the VM, check `nproc` and `free -m`; on the observer set `ARM=vm`
   and `SERVICE_IP=<VM IP>`, render, start, `check_targets.sh`.
5. Guest overhead, per configuration (record the values in `docs/versions.md`):
   `sudo systemctl stop g7-ai; free -m` then
   `sudo systemctl start g7-ai; sleep 30; free -m`.

| File | Role |
|---|---|
| `vm/g7-ai.service` | systemd unit of the API (mock for now; multiprocess dir `/run/g7-ai` emptied at each start) |
| `vm/process-exporter.yml` | groups the Uvicorn process serving port 8000 (and its workers) as `groupname="ai-service"` |
| `vm/setup_vm.sh` | installation inside the VM (exits 1 on any failure) |
| `vm/hyperv_resize.ps1`, `vm/vbox_resize.sh` | apply C1–C4 to the VM |
