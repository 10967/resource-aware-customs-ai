#!/usr/bin/env bash

# Usage (inside the Ubuntu VM, as user g7):
#   ./setup_vm.sh <git-repository-url> <model-file> [branch]
#
# Installs the VM arm: the AI service as a systemd unit (port 8000),
# node_exporter (port 9100) and process-exporter (port 9256).
#   SERVICE_IMAGE [mock]: mock -> g7-ai.service (infrastructure/mock-api)
#                         real -> g7-ai-real.service (api/ + models/model.joblib)
#   OBSERVER_IP=<ip>: opens these ports to the observer if ufw is active.
#
# Model: models/model.joblib is stored with Git LFS. The repository is cloned
# with GIT_LFS_SKIP_SMUDGE=1 and LFS content is never downloaded here (shared
# GitHub LFS quota). Copy the model from the host first, e.g.:
#   scp models/model.joblib g7@<vm-ip>:/home/g7/model.joblib
# and pass that path as <model-file>. The script stops if the file is a Git
# LFS pointer or if its SHA-256 differs from the one in docs/versions.md.
#
# Prerequisite: python3.11 with its venv module (same minor version as the
# container images). Ubuntu 22.04 ships 3.10: install 3.11 first. The
# installation method is still OPEN (to be chosen by the group and recorded
# in docs/versions.md).
#
# Exits 1 on any failure.

set -euo pipefail

USAGE="usage: setup_vm.sh <git-repository-url> <model-file> [branch]"
REPO_URL="${1:?$USAGE}"
MODEL_SRC="${2:?$USAGE}"
BRANCH="${3:-develop}"
SERVICE_IMAGE="${SERVICE_IMAGE:-mock}"

APP_DIR=/opt/g7/app
VENV=/opt/g7/venv
PYTHON=python3.11

PE_VERSION=0.8.7
PE_TARBALL="process-exporter-${PE_VERSION}.linux-amd64.tar.gz"
PE_URL="https://github.com/ncabatoff/process-exporter/releases/download/v${PE_VERSION}/${PE_TARBALL}"
PE_SHA256=6d274cca5e94c6a25e55ec05762a472561859ce0a05b984aaedb67dd857ceee2

fail() { echo "ERROR: $*" >&2; exit 1; }

# --- Checks -------------------------------------------------------------------
[ "$(id -un)" = "g7" ] || fail "run this script as user g7 (the service runs as g7)"

case "$SERVICE_IMAGE" in
    mock) UNIT=g7-ai; OTHER_UNIT=g7-ai-real ;;
    real) UNIT=g7-ai-real; OTHER_UNIT=g7-ai ;;
    *) fail "SERVICE_IMAGE must be 'mock' or 'real' (got '${SERVICE_IMAGE}')" ;;
esac

if ! command -v "$PYTHON" > /dev/null || ! "$PYTHON" -m venv --help > /dev/null 2>&1; then
    echo "$PYTHON with the venv module is required (match the container images)." >&2
    fail "install it with the method chosen by the group, then rerun"
fi

# Model: real file, not a Git LFS pointer (SHA-256 checked after the clone)
[ -f "$MODEL_SRC" ] || fail "model file not found: ${MODEL_SRC} (copy it from the host with scp)"
MODEL_SIZE=$(wc -c < "$MODEL_SRC" | tr -d ' ')
if [ "$(head -c 23 "$MODEL_SRC" | tr -d '\000')" = "version https://git-lfs" ]; then
    fail "${MODEL_SRC} is a Git LFS pointer (${MODEL_SIZE} bytes), not the model: copy the real file from the host"
fi
[ "$MODEL_SIZE" -ge 1024 ] || fail "${MODEL_SRC} is only ${MODEL_SIZE} bytes: not the model"

# --- System packages ------------------------------------------------------------
sudo apt-get update
sudo apt-get install -y git curl prometheus-node-exporter

# --- Application ------------------------------------------------------------------
sudo mkdir -p /opt/g7
sudo chown g7:g7 /opt/g7

# Never download Git LFS content in the VM: the clone keeps the pointer file
export GIT_LFS_SKIP_SMUDGE=1

if [ -d "$APP_DIR/.git" ]; then
    echo ">> $APP_DIR already exists: keeping it (update with: GIT_LFS_SKIP_SMUDGE=1 git pull)"
else
    git clone --branch "$BRANCH" "$REPO_URL" "$APP_DIR"
fi

# Model SHA-256 must equal the single value recorded in docs/versions.md
EXPECTED_SHA=$(grep 'model.joblib' "$APP_DIR/docs/versions.md" | grep -i 'sha-256' \
    | grep -oE '\b[0-9a-f]{64}\b' | sort -u || true)
[ -n "$EXPECTED_SHA" ] || fail "no model SHA-256 found in $APP_DIR/docs/versions.md"
[ "$(echo "$EXPECTED_SHA" | wc -l)" -eq 1 ] || fail "several model SHA-256 values in docs/versions.md"
ACTUAL_SHA=$(sha256sum "$MODEL_SRC" | cut -d' ' -f1)
[ "$ACTUAL_SHA" = "$EXPECTED_SHA" ] \
    || fail "SHA-256 of ${MODEL_SRC} is ${ACTUAL_SHA}, docs/versions.md expects ${EXPECTED_SHA}"
echo ">> Model verified: ${MODEL_SIZE} bytes, SHA-256 ${ACTUAL_SHA}"

install -m 0644 "$MODEL_SRC" "$APP_DIR/models/model.joblib"

"$PYTHON" -m venv "$VENV"
if [ "$SERVICE_IMAGE" = "mock" ]; then
    "$VENV/bin/pip" install --no-cache-dir -r "$APP_DIR/infrastructure/mock-api/requirements.txt"
else
    # Same run-time requirements as Dockerfile.real: requirements.txt minus
    # infrastructure/dev-packages.txt, plus infrastructure/runtime-extra-pins.txt,
    # all pinned, no extra download (--no-deps)
    awk 'NR == FNR { gsub(/\r/, ""); if ($0 !~ /^[[:space:]]*(#|$)/) { n = tolower($1); gsub(/_/, "-", n); skip[n] = 1 }; next }
         { gsub(/\r/, ""); if ($0 ~ /^[[:space:]]*(#|$)/) next;
           n = tolower($0); sub(/[=<>!~;[ ].*/, "", n); gsub(/_/, "-", n); if (!(n in skip)) print }' \
        "$APP_DIR/infrastructure/dev-packages.txt" "$APP_DIR/requirements.txt" > /tmp/g7-runtime-requirements.txt
    grep -vE '^[[:space:]]*(#|$)' "$APP_DIR/infrastructure/runtime-extra-pins.txt" >> /tmp/g7-runtime-requirements.txt
    "$VENV/bin/pip" install --no-cache-dir --only-binary=:all: --no-deps -r /tmp/g7-runtime-requirements.txt
    "$VENV/bin/pip" check
fi

sudo cp "$APP_DIR/infrastructure/vm/g7-ai.service" /etc/systemd/system/g7-ai.service
sudo cp "$APP_DIR/infrastructure/vm/g7-ai-real.service" /etc/systemd/system/g7-ai-real.service

# --- process-exporter (pinned release, checksum verified) ---------------------------
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

curl -fsSL -o "$TMP/$PE_TARBALL" "$PE_URL"
echo "${PE_SHA256}  $TMP/$PE_TARBALL" | sha256sum -c -
tar -xzf "$TMP/$PE_TARBALL" -C "$TMP"
sudo install -m 0755 "$TMP/process-exporter-${PE_VERSION}.linux-amd64/process-exporter" /usr/local/bin/process-exporter

sudo tee /etc/systemd/system/g7-process-exporter.service > /dev/null <<EOF
[Unit]
Description=process-exporter for the G7 AI service
After=network-online.target
Wants=network-online.target

[Service]
Type=exec
User=g7
ExecStart=/usr/local/bin/process-exporter -config.path ${APP_DIR}/infrastructure/vm/process-exporter.yml -web.listen-address :9256
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF

# --- Start services --------------------------------------------------------------
sudo systemctl daemon-reload
sudo systemctl disable --now "$OTHER_UNIT" 2> /dev/null || true
sudo systemctl enable --now prometheus-node-exporter g7-process-exporter "$UNIT"

# --- Firewall (only if requested and ufw is active) ---------------------------------
if [ -n "${OBSERVER_IP:-}" ] && sudo ufw status | grep -q "Status: active"; then
    sudo ufw allow from "$OBSERVER_IP" to any port 8000,9100,9256 proto tcp
fi

# --- Checks ------------------------------------------------------------------------
# Up = /health 200 and, for the real API, the model loaded
for i in $(seq 1 30); do
    if body=$(curl -fs --max-time 30 http://localhost:8000/health); then
        case "$body" in
            *'"model_status"'*) [[ "$body" =~ \"model_status\":\ *\"loaded\" ]] && break ;;
            *) break ;;
        esac
    fi
    [ "$i" -eq 30 ] && fail "AI service did not start: journalctl -u ${UNIT}"
    sleep 2
done

curl -fs http://localhost:9100/metrics | grep -c '^node_memory_MemTotal_bytes' > /dev/null \
    || fail "node_exporter not answering on :9100"
curl -fs http://localhost:9256/metrics | grep -c 'groupname="ai-service"' > /dev/null \
    || fail "process-exporter does not see the ai-service group on :9256"

echo ">> VM arm ready (${SERVICE_IMAGE} API, unit ${UNIT}): API :8000, node_exporter :9100, process-exporter :9256"
echo ">> nproc=$(nproc)  $(free -m | awk '/^Mem:/ {print "mem_total_mb=" $2}')"
