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
- Two images for `ai-service`: `SERVICE_IMAGE=mock` (**default**, every
  response has `"mock": true`, numbers never reported) and
  `SERVICE_IMAGE=real` (`api/` + `models/model.joblib`, `Dockerfile.real`).
  The real image passes the whole contract, counter included (see below).
- `scripts/contract_check.sh <url> [payload]`: the contract below, checked
  automatically (exit 1 at the first deviation). Run it after every backend or
  model change.

## State of the real API against the contract

Checked on this PC with `SERVICE_IMAGE=real ./scripts/deploy.sh C1` and
`MODEL_FILE=../models/model.joblib ./scripts/contract_check.sh http://localhost:8000 payloads/real.validation.json`
(validation tests, not results):

| Check | Result |
|---|---|
| Model file: not an LFS pointer, SHA-256 of `docs/versions.md` | pass |
| Model loads under Python 3.11 with `requirements.txt` | pass (~5 s, no version warning) |
| `GET /health` 200 with `"model_status":"loaded"` | pass |
| `GET /metrics` exposes `inference_duration_seconds` | pass (through a 307 from `/metrics/`) |
| `POST /predict` 200 with `payloads/real.validation.json` | pass |
| 200 concurrent requests, all 200 | pass |
| `inference_duration_seconds_count` aggregated over the 2 workers | pass (2026-12-30, `customs-risk-api-real:1.0`, C1 limits: 201 on 10/10 scrapes) |
| C1 memory (`memory_check.sh`): no OOM, working set < 90 % of 2 GB | pass (882 MB working set, 1170 MB start-up peak) |

## Checklist for the backend owner (`api/`)

- [x] (done in `73ad0b5`) `/metrics` in **multiprocess mode** when `PROMETHEUS_MULTIPROC_DIR` is
      set (the images and the VM unit set it), default registry otherwise (so
      the unit tests keep working):
      ```python
      import os
      from prometheus_client import (CONTENT_TYPE_LATEST, REGISTRY,
                                     CollectorRegistry, generate_latest, multiprocess)

      def get_metrics():
          if "PROMETHEUS_MULTIPROC_DIR" in os.environ:
              registry = CollectorRegistry()
              multiprocess.MultiProcessCollector(registry)
          else:
              registry = REGISTRY
          return Response(content=generate_latest(registry), media_type=CONTENT_TYPE_LATEST)
      ```
      Done when `contract_check.sh` passes its last check (count = previous + 200
      on 10/10 scrapes).
- [ ] `/health` returns **HTTP 503** while the model is not loaded (today: 200
      with `"model_status":"unavailable"`). The image's HEALTHCHECK and the
      scripts work around it by reading the body; a 503 makes every client safe.
- [ ] **Load the model at start-up** (FastAPI lifespan), not on the first
      request: today the first `/health` or `/predict` of each worker loads it
      (~5 s), and that first `/predict` is counted in
      `inference_duration_seconds`.
- [ ] **Separate `requirements-dev.txt`** (pytest, pluggy, iniconfig, httpx,
      httpcore, colorama, pygments, watchfiles, python-dotenv, pyyaml, tomli,
      exceptiongroup, certifi) from `requirements.txt` (run time only). Until
      then the infrastructure filters them with `dev-packages.txt`.
- [ ] **Pin the pandas dependencies** in `requirements.txt`: `python-dateutil`,
      `pytz`, `tzdata` are required by pandas 2.2.3 but not pinned (pip takes
      the latest). Resolved on 2026-12-14: `python-dateutil==4.0.0`,
      `pytz==2026.6`, `tzdata==2026.6`; then `infrastructure/runtime-extra-pins.txt`
      can be deleted.
- [ ] **Delete `api/tests/test`**: it is not a test but a prompt text, with
      personal names and a local Windows path, and it would be copied into any
      image built with `COPY api/` (excluded by `Dockerfile.real.dockerignore`).
- [ ] Optional: also answer on `/metrics/` (Prometheus scrapes it and gets a
      307 today, counted in `http_requests_total`).

## Checklist for the ML owner (`models/`)

- [ ] **Exact list of `input_columns`** with, for each: type, unit and valid
      domain. Known from the model itself today (16 columns):
      numeric `Tax Rate`, `Net Mass`, `Item Price`, `Year`, `Month`, `Day`;
      categorical integer codes `Office ID` (43 learned values), `Import Type`
      (27), `Import Use` (14), `Payment Type` (9), `Mode of Transport` (6),
      `HS6 Code` (2337); categorical text `Country of Departure` (98),
      `Country of Origin` (114), `Tax Type` (48), `Country of Origin Indicator`
      (6). Units and numeric ranges are not known.
- [ ] **One valid example row** (a real declaration of the test set) to
      replace `payloads/real.template.json`; Locust needs it too.
      `payloads/real.validation.json` only holds the training medians / most
      frequent categories learned by the model.
- [ ] **Loading test under Python 3.11** with the versions of
      `requirements.txt` (numpy 2.2.6), since the model was saved with Python
      3.13.18 and numpy 2.4.6 (`models/versions.json`): passed on this PC, to be
      confirmed by the ML owner and recorded in `docs/versions.md`. Or re-save
      the model with the serving versions.
- [ ] **Fix the `.gitignore` rule `.idea/models/model.joblib`**: it matches
      nothing useful. Decide whether `models/model.joblib` stays in Git LFS
      (then remove the rule) or leaves the repository (then `models/model.joblib`).
- [ ] When the model changes: update its **size and SHA-256 in
      `docs/versions.md`** in the same commit (`contract_check.sh` and
      `vm/setup_vm.sh` refuse any other file).

## Model distribution (Git LFS)

`models/model.joblib` is ~266 MB in Git LFS; the free GitHub LFS bandwidth is
1 GB per month for the repository (~3 downloads). Fetch it once, then copy it
(USB key, `scp`, shared link) to each PC and VM, and check its SHA-256 there
(README §15). Never `git lfs pull` on every PC.

## Expected from the benchmarking owner (`benchmark/`)

- `benchmark/locustfile.py`, targeting `--host http://SERVICE_IP:8000`
  (`POST /predict`, `GET /health`), run on the observer. The request body
  differs between the mock (`payloads/mock.json`, flat) and the real API
  (`payloads/real.validation.json`, `{"sample_id", "input_data"}`).
- The warm-up duration, run length and repetitions of the protocol
  (infrastructure minimum: 60 s warm-up, 3 repetitions).
- Results under `results/raw/` (not committed).

## The commands to know

```bash
./scripts/deploy.sh C3                                   # service PC (MONITORING=none in two-machine mode, SERVICE_IMAGE=real for the real API)
./scripts/reset.sh                                       # before EVERY repetition
./scripts/verify_limits.sh                               # effective limits = configs/<config>.env
./scripts/contract_check.sh http://localhost:8000        # API contract (payload as 2nd argument for the real API)
cd observer && ./render_targets.sh && docker compose up -d   # observer PC
PROM=http://localhost:9090 ../scripts/check_targets.sh   # observer: all targets up
./check_session.sh                                       # observer: declared ARM and CONFIG = what really runs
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
sum(increase(inference_duration_seconds_count{job="ai-service",arm!="vm"}[5m])) / 300

# Server-side P95 inference latency (ms) over the run (0.50 / 0.99 for P50 / P99)
1000 * histogram_quantile(0.95, sum by (le) (increase(inference_duration_seconds_bucket{job="ai-service",arm!="vm"}[5m])))
```

`increase()` extrapolates to the window edges (a few % of error). For an exact
request count, take `sum(inference_duration_seconds_count{job="ai-service",arm!="vm"})`
at the end of the window minus its value at the start (query with `time=`).
VM arm: use the queries of the dashboard row "VM arm" (README §7).

CPU throttling stays at 0 by design (quota = cores of the cpuset): read CPU
saturation as CPU used reaching the limit, together with latency.
