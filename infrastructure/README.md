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
> and returns random predictions. See [§10](#10-integrating-the-real-api-and-model).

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
>> Configuration C1 deployed and monitored
```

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
| Grafana | http://localhost:3000 | login `admin` / `admin`; dashboard: http://localhost:3000/d/customs-risk-infra |
| cAdvisor | http://localhost:8080/containers/ | raw container metrics |

Example request:

```bash
curl -X POST http://localhost:8000/predict -H "Content-Type: application/json" \
  -d '{"declared_value": 1200.5, "weight": 30, "quantity": 10, "country_origin": "CN", "product_category": "electronics", "previous_anomalies": 1}'
# {"risk_class":1,"risk_probability":0.594,"inference_time_ms":19.99}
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

## 8. Scripts reference

All scripts are in `scripts/`, can be run from any directory, and return
`0` on success, `1` on failure.

| Script | Purpose | Usage | Fails (exit 1) when |
|---|---|---|---|
| `deploy.sh` | Build and (re)start the API with a configuration, start the monitoring, then run `verify_limits.sh` and `check_targets.sh` | `./scripts/deploy.sh C1\|C2\|C3\|C4` | unknown config, a container cannot start (e.g. port in use), `/health` not answering after 60 s, limits mismatch, target not up |
| `reset.sh` | Restart ai-service only between two runs (counters back to 0, fresh memory, same limits), wait for `/health`, check targets | `./scripts/reset.sh` | API not answering after 60 s, Prometheus not answering, target not up |
| `verify_limits.sh` | Compare `NanoCpus`, `Memory`, `MemorySwap`, `CpusetCpus` of ai-service with `configs/<config>.env` | `./scripts/verify_limits.sh [C1..C4]` (default: deployed config) | any value differs (`MISMATCH`) |
| `check_targets.sh` | Wait until every Prometheus target is `up` | `./scripts/check_targets.sh [timeout_s]` (default 60) | Prometheus not answering, or a target still not up at timeout |
| `collect_stats.sh` | Append `docker stats` of ai-service to a CSV until stopped (Ctrl+C) | `./scripts/collect_stats.sh results/C1_run1_stats.csv 1` | the CSV cannot be written |

`collect_stats.sh` is an independent cross-check: `docker stats` itself takes
about 2 s, so with an interval of 1 s the effective sampling is ~one line every
3 s. Its `cpu_percent` is relative to one core (100 % = 1 core).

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

Once delivered, the infrastructure owner switches the image from `mock-api/`
to `api/` + `ml/model.joblib` (Dockerfile and build context) and re-validates
C1–C4 with `deploy.sh`.

## 11. Troubleshooting

| Problem | Fix |
|---|---|
| `ports are not available` / `bind: ... address` | Find the owner of the port (`docker ps`; on Windows `Get-NetTCPConnection -LocalPort 9090 -State Listen`), stop it, or use custom ports ([§9](#9-custom-ports)) |
| `check_targets.sh`: a target is `down` | `docker compose ps` then `docker logs <container>`; redeploy with `./scripts/deploy.sh <config>` |
| `verify_limits.sh`: `MISMATCH` | Redeploy with `./scripts/deploy.sh <config>`; check that the Docker VM has at least 4 CPUs (`docker info`) since cpuset `0,1` / `2,3` must exist |
| Container killed for lack of memory | `docker inspect -f '{{.State.OOMKilled}}' ai-service` returns `true`; it also appears in `container_oom_events_total`. Expected under memory saturation tests; otherwise check the memory working set against the limit |
| Dashboard shows "No data" | Check the `Configuration` variable at the top (select `All` or the deployed config) and that traffic is running (latency is empty without requests) |

## 12. Known limitations

- **The current API is a mock**: its predictions are random and its "inference"
  is a synthetic CPU loop. Mock results validate the pipeline only and **must
  not be reported** as results of the project.
- **Single host**: everything runs in one Docker VM; Locust runs on the same
  machine and consumes CPU outside the containers' limits.
- **Monitoring shares the Docker VM**: it is pinned to other cores (2,3) and
  limited, but memory, disk and the hypervisor are shared.
- **Inference latency is server-side**: it covers the prediction code only.
  End-to-end latency (network, queueing, serialization) comes from Locust.
- The latency histogram uses default buckets (5, 10, 25, 50, 75, 100, 250,
  500 ms, …): quantiles are interpolated within these buckets.
