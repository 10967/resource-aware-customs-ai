#!/usr/bin/env bash

# Usage (inside the Ubuntu VM, as user g7):
#   ./setup_vm.sh <git-repository-url> [branch]
#
# Installs the VM arm: the AI service as a systemd unit (port 8000),
# node_exporter (port 9100) and process-exporter (port 9256).
# Optional: OBSERVER_IP=<ip> opens these ports to the observer if ufw is active.
#
# Prerequisite: python3.11 with its venv module (same minor version as the
# container image). Ubuntu 22.04 ships 3.10: install 3.11 first with the method
# chosen by the group, and record it in docs/versions.md.
#
# Exits 1 on any failure.

set -euo pipefail

REPO_URL="${1:?usage: setup_vm.sh <git-repository-url> [branch]}"
BRANCH="${2:-develop}"

APP_DIR=/opt/g7/app
VENV=/opt/g7/venv
PYTHON=python3.11

PE_VERSION=0.8.7
PE_TARBALL="process-exporter-${PE_VERSION}.linux-amd64.tar.gz"
PE_URL="https://github.com/ncabatoff/process-exporter/releases/download/v${PE_VERSION}/${PE_TARBALL}"
PE_SHA256=6d274cca5e94c6a25e55ec05762a472561859ce0a05b984aaedb67dd857ceee2

# --- Checks -------------------------------------------------------------------
[ "$(id -un)" = "g7" ] || { echo "Run this script as user g7 (the service runs as g7)" >&2; exit 1; }

if ! command -v "$PYTHON" > /dev/null || ! "$PYTHON" -m venv --help > /dev/null 2>&1; then
    echo "$PYTHON with the venv module is required (match the container image)." >&2
    echo "Install it with the method chosen by the group, then rerun." >&2
    exit 1
fi

# --- System packages ------------------------------------------------------------
sudo apt-get update
sudo apt-get install -y git curl prometheus-node-exporter

# --- Application ------------------------------------------------------------------
sudo mkdir -p /opt/g7
sudo chown g7:g7 /opt/g7

if [ -d "$APP_DIR/.git" ]; then
    echo ">> $APP_DIR already exists: keeping it (update it with git pull if needed)"
else
    git clone --branch "$BRANCH" "$REPO_URL" "$APP_DIR"
fi

"$PYTHON" -m venv "$VENV"
"$VENV/bin/pip" install --no-cache-dir -r "$APP_DIR/infrastructure/mock-api/requirements.txt"

sudo cp "$APP_DIR/infrastructure/vm/g7-ai.service" /etc/systemd/system/g7-ai.service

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
sudo systemctl enable --now prometheus-node-exporter g7-process-exporter g7-ai

# --- Firewall (only if requested and ufw is active) ---------------------------------
if [ -n "${OBSERVER_IP:-}" ] && sudo ufw status | grep -q "Status: active"; then
    sudo ufw allow from "$OBSERVER_IP" to any port 8000,9100,9256 proto tcp
fi

# --- Checks ------------------------------------------------------------------------
for i in $(seq 1 30); do
    curl -fs http://localhost:8000/health > /dev/null && break
    if [ "$i" -eq 30 ]; then
        echo "AI service did not start: journalctl -u g7-ai" >&2
        exit 1
    fi
    sleep 2
done

curl -fs http://localhost:9100/metrics | grep -q '^node_memory_MemTotal_bytes' \
    || { echo "node_exporter not answering on :9100" >&2; exit 1; }
curl -fs http://localhost:9256/metrics | grep -q 'groupname="ai-service"' \
    || { echo "process-exporter does not see the ai-service group on :9256" >&2; exit 1; }

echo ">> VM arm ready: API :8000, node_exporter :9100, process-exporter :9256"
echo ">> nproc=$(nproc)  $(free -m | awk '/^Mem:/ {print "mem_total_mb=" $2}')"
