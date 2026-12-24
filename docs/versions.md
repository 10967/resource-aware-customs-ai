# Software versions

Fill in one column per PC on the day of the sessions. Leave a field empty
rather than guessing; write the command output, not an estimate.

## Fixed by the repository

These versions are pinned in the repository files (source in brackets).

| Component | Version |
|---|---|
| Python base image (container arm) | `python:3.11-slim` (`infrastructure/Dockerfile`) |
| FastAPI / Uvicorn / prometheus-client (mock) | 0.115.0 / 0.30.6 / 0.21.0 (`infrastructure/mock-api/requirements.txt`) |
| cAdvisor | `ghcr.io/google/cadvisor:v0.61.1` (`infrastructure/docker-compose.yml`) |
| Prometheus | `prom/prometheus:v2.54.1` (`docker-compose.yml`, `observer/docker-compose.yml`) |
| Grafana | `grafana/grafana:11.2.0` (`docker-compose.yml`, `observer/docker-compose.yml`) |
| process-exporter (VM arm) | v0.8.7 (`infrastructure/vm/setup_vm.sh`) |
| node_exporter (VM arm) | Ubuntu package `prometheus-node-exporter`: record the installed version below |

## Per PC

| Item | Command | PC1 | PC2 | PC3 | PC4 |
|---|---|---|---|---|---|
| Role (service / observer) | — | | | | |
| OS and version | `winver` / `lsb_release -ds` | | | | |
| Docker Engine | `docker version --format '{{.Server.Version}}'` | | | | |
| Docker Compose | `docker compose version --short` | | | | |
| Docker VM CPUs / memory | `docker info --format '{{.NCPU}} {{.MemTotal}}'` | | | | |
| WSL 2 settings (Windows) | content of `%UserProfile%\.wslconfig` | | | | |
| Hypervisor and version | Hyper-V / VirtualBox `VBoxManage --version` | | | | |
| Git | `git --version` | | | | |
| Locust (observer) | `locust --version` | | | | |

## VM arm (inside the guest)

| Item | Command | PC1 VM | PC3 VM |
|---|---|---|---|
| Guest OS | `lsb_release -ds` | | |
| Kernel | `uname -r` | | |
| Python 3.11 installation method | — | | |
| Python version | `python3.11 --version` | | |
| node_exporter version | `prometheus-node-exporter --version` | | |
| process-exporter version | `process-exporter -version` | | |

## Guest overhead (VM arm)

`free -m` "used" column, service stopped then started (README §14).

| Config | PC1: stopped (MB) | PC1: started (MB) | PC3: stopped (MB) | PC3: started (MB) |
|---|---|---|---|---|
| C1 | | | | |
| C2 | | | | |
| C3 | | | | |
| C4 | | | | |

## Real API image (`infrastructure/Dockerfile.real`)

Run-time packages are the pinned root `requirements.txt` minus
`infrastructure/dev-packages.txt` (installed with `--no-deps`, then `pip check`).

| Component | Version (source: `requirements.txt`) |
|---|---|
| Python base image | `python:3.11-slim` |
| scikit-learn / joblib / numpy / pandas / scipy | 1.6.1 / 1.6.0 / 2.2.6 / 2.2.3 / 1.15.3 |
| FastAPI / Uvicorn / prometheus_client | 0.162.5 / 0.54.0 / 0.26.0 |

## Model (`models/model.joblib`)

Distributed with Git LFS; copied from PC to PC, never re-downloaded on each PC
(README section 15). `contract_check.sh` (`MODEL_FILE=`) and
`vm/setup_vm.sh` read the reference SHA-256 from the row below: keep exactly
one 64-hex value on it.

| Item | Value |
|---|---|
| Size of `models/model.joblib` (bytes) | 265932506 |
| SHA-256 of `models/model.joblib` | 5454e2fee1f09c67ec5945c2bcef43c5fb55ce03ef1ca8c7c8d333b60f2a6d29 |
| Training environment (`models/versions.json`) | Python 3.13.18, scikit-learn 1.6.1, joblib 1.6.0, pandas 2.2.3, numpy 2.4.6 |
| Load test under the serving versions | loads under Python 3.11.15 with the `requirements.txt` versions (numpy 2.2.6), no version warning |

### SHA-256 check per PC and VM

Run on every service PC and in every VM before a session
(`sha256sum models/model.joblib`, or `Get-FileHash models\model.joblib` in PowerShell).

| Machine | SHA-256 matches (yes / no) | Date |
|---|---|---|
| PC1 | | |
| PC2 | | |
| PC3 | | |
| PC4 | | |
| PC1 VM | | |
| PC3 VM | | |
