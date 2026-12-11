# Handover — Infrastructure for the benchmarking team (G7)

## Ready to use

- 4 resource configurations, applied and verified automatically:
  C1 (1 vCPU / 2 GB), C2 (2 / 2), C3 (1 / 4), C4 (2 / 4), no swap, 2 Uvicorn
  workers everywhere, API on cores 0 / 0,1, monitoring isolated on cores 2,3.
- Monitoring: cAdvisor + Prometheus (scrape every 5 s) + Grafana dashboard
  provisioned automatically ("Customs Risk AI - Infrastructure").
- Server-side inference latency histogram, correct across workers.
- Full documentation: [README.md](README.md) (procedure in §6, metrics in §7).

## The 5 commands to know (from `infrastructure/`)

```bash
./scripts/deploy.sh C3        # deploy a configuration + verify limits and monitoring
./scripts/reset.sh            # before EVERY repetition: counters to 0, fresh memory
./scripts/check_targets.sh    # Prometheus sees the API and cAdvisor (all "up")
./scripts/verify_limits.sh    # effective limits = configs/<config>.env
docker compose down           # stop everything (data volumes kept)
```

Every script exits `1` on failure: do not measure if one fails.

## URLs

| What | URL |
|---|---|
| API (Locust `--host`) | http://localhost:8000 (`POST /predict`, `GET /health`) |
| Grafana | http://localhost:3000/d/customs-risk-infra (admin / admin) |
| Prometheus | http://localhost:9090 |
| cAdvisor | http://localhost:8080/containers/ |

## Procedure for one run

`deploy.sh <config>` (once per config) → `reset.sh` → **60 s warm-up** (not
analysed) → Locust for the measurement period → collect → `reset.sh` → next
repetition (at least 3 per configuration, same load profile).

## PromQL for the analysis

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
Time series for plots: the dashboard queries in README §7 via
`/api/v1/query_range` (example in README §6).

## Pending

- **Real API + model**: `api/` and `ml/model.joblib` are not delivered yet.
  The current API is a **mock** (random predictions, synthetic CPU load):
  use it to rehearse the procedure and the Locust scripts only — **do not
  report its numbers**. The infrastructure will be switched and re-validated
  (C1–C4) when the API team delivers (contract in README §10).
- CPU throttling stays at 0 by design (quota = cores of the cpuset): read CPU
  saturation as CPU used reaching the limit, together with latency.
