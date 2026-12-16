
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

The request payload must be provided by the backend/ML team and must match the integrated model input schema.

Set the API address:

```powershell
$env:API_HOST="http://127.0.0.1:8000"
```

Run Locust with 10 users:

```powershell
locust -f locust\locustfile.py --headless -u 10 -r 2 -t 5m --csv results\raw\C1-Low-R1
```

The command above is an example for a future pilot or benchmark run. It must only be executed after the real API and valid payload are available.

## 6. Performance metrics

- Mean response time
- P95 and P99 latency
- Successful throughput (requests/second)
- Error rate
- CPU utilization
- Memory consumption
- CPU throttling
- Successful requests per allocated vCPU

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
