# Handover — Infrastructure interfaces (G7)

## Ready to use

- 4 resource configurations, applied and verified automatically:
  C1 (1 vCPU / 2 GB), C2 (2 / 2), C3 (1 / 4), C4 (2 / 4), no swap, 2 Uvicorn
  workers everywhere, API on cores 0 / 0,1, cAdvisor on cores 2,3.
- Container arm: single machine (`./scripts/deploy.sh C1`) or two machines
  (`MONITORING=none` on the service PC + `observer/` on the observer PC).
- VM arm: `vm/` files ready, **not yet run on a real VM**.
- Dashboard "Customs Risk AI - Infrastructure" provisioned automatically, with
  a "VM arm" row. Full documentation: [README.md](README.md).
- The API is still the **mock** (`"mock": true` in every response): its numbers
  are never reported.

## Expected from the API owner (`api/`)

| Interface | Expected | State of `origin/feature/backend-api` (last fetched commit `9a201bb`) |
|---|---|---|
| Location | `api/` at the repository root, FastAPI `app` | present, module `api.app.main:app` |
| Python | 3.11 (same minor as the image and the VM) | committed `__pycache__` files are `cpython-310`: check the version used |
| Dependencies | pinned `requirements.txt`, without test-only packages in the image | `requirements.txt` at the repository root, includes `pytest` |
| `GET /health` | HTTP 200 once the model is loaded | present (`{"status": "healthy", ...}`), does not check the model |
| `POST /predict` | same JSON contract as the mock, or agreed with the benchmarking owner | `predict.py` empty |
| `GET /metrics` | `prometheus_client` multiprocess mode, as in `mock-api/main.py` | missing |
| Latency metric | `Histogram` named `inference_duration_seconds` around the model call only | missing |
| Port, workers | 8000; workers fixed by `UVICORN_WORKERS` (2) | — |

## Expected from the ML owner (`ml/`)

- `ml/model.joblib` at the repository root (not present yet), loaded once per
  worker at startup. Each worker holds its own copy: the memory footprint is
  about 2 × the loaded model, to be checked against the 2 GB of C1/C2.
- The scikit-learn / joblib versions used to save it, recorded in
  `docs/versions.md` (the API must load it with the same versions).

## Expected from the benchmarking owner (`benchmark/`)

- `benchmark/locustfile.py`, targeting `--host http://SERVICE_IP:8000`
  (`POST /predict`, `GET /health`), run on the observer.
- The warm-up duration, run length and repetitions of the protocol
  (infrastructure minimum: 60 s warm-up, 3 repetitions).
- Results under `results/raw/` (not committed).

## The 5 commands to know

```bash
./scripts/deploy.sh C3                                   # service PC (MONITORING=none in two-machine mode)
./scripts/reset.sh                                       # before EVERY repetition
./scripts/verify_limits.sh                               # effective limits = configs/<config>.env
cd observer && ./render_targets.sh && docker compose up -d   # observer PC
PROM=http://localhost:9090 ../scripts/check_targets.sh   # observer: all targets up
```

Every script exits `1` on failure: do not measure if one fails.

## URLs

| What | URL |
|---|---|
| API (Locust `--host`) | http://SERVICE_IP:8000 (`localhost` in single-machine mode) |
| Grafana | http://localhost:3000/d/customs-risk-infra on the observer |
| Prometheus | http://localhost:9090 on the observer |
| cAdvisor (container arm) | http://SERVICE_IP:8080/containers/ |

## PromQL for the analysis (container arm)

Evaluate at the **end** of the measurement window, with the window set to its
duration (here `5m` = 300 s; replace both). Each query returns one value.

```promql
# Mean CPU used (cores) over the run
avg_over_time(sum(rate(container_cpu_usage_seconds_total{name="ai-service"}[30s]) and on(id) topk(1, container_start_time_seconds{name="ai-service"}))[5m:5s])

# Peak memory working set (bytes) over the run
max_over_time(sum(container_memory_working_set_bytes{name="ai-service"} and on(id) topk(1, container_start_time_seconds{name="ai-service"}))[5m:5s])

# Mean throughput (req/s) over the run
sum(increase(inference_duration_seconds_count{job="ai-service"}[5m])) / 300

# Server-side P95 inference latency (ms) over the run (0.50 / 0.99 for P50 / P99)
1000 * histogram_quantile(0.95, sum by (le) (increase(inference_duration_seconds_bucket{job="ai-service"}[5m])))
```

`increase()` extrapolates to the window edges (a few % of error). For an exact
request count, take `sum(inference_duration_seconds_count{job="ai-service"})`
at the end of the window minus its value at the start (query with `time=`).
VM arm: use the queries of the dashboard row "VM arm" (README §7).

CPU throttling stays at 0 by design (quota = cores of the cpuset): read CPU
saturation as CPU used reaching the limit, together with latency.
