#!/bin/bash
# Runs as root on the e2-micro VM (Container-Optimized OS) on every boot, as the instance's
# "startup-script" metadata. Starts Prometheus, Grafana, demo-app and a load generator.
#
# Also used by deploy/gcp-vm/vm-incident.sh, which streams this file over SSH:
#   sudo bash -s -- demo-app-only <none|memory_leak|errors_latency>
#
# The images are not pulled from a registry: setup-vm.sh streams them to the VM with
# `docker load`. Nothing secret is stored in instance metadata.
set -euo pipefail

ACTION="${1:-all}"
FAULT_OVERRIDE="${2:-}"

MD=http://metadata.google.internal/computeMetadata/v1
md() { curl -fsS -H 'Metadata-Flavor: Google' "$MD/$1"; }
attr() { md "instance/attributes/$1"; }

PROJECT="$(md project/project-id)"
ADMIN_SECRET="$(attr lab-admin-secret)"
FAULT_MODE="${FAULT_OVERRIDE:-$(attr fault-mode 2>/dev/null || echo none)}"
case "$FAULT_MODE" in none|memory_leak|errors_latency) ;; *) echo "bad fault mode: $FAULT_MODE" >&2; exit 2 ;; esac

LAB=/var/lib/lab
mkdir -p "$LAB"
export DOCKER_CONFIG="$LAB/docker-config"   # the COS root filesystem is mostly read-only
mkdir -p "$DOCKER_CONFIG"

log() { echo "[lab] $*"; }

IMG_GRAFANA=grafana-lab:lab
IMG_PROM=prometheus-lab:lab
IMG_APP=demo-app:lab

for img in "$IMG_APP" "$IMG_PROM" "$IMG_GRAFANA"; do
  if ! docker image inspect "$img" >/dev/null 2>&1; then
    log "image $img is not loaded yet; deploy/gcp-vm/setup-vm.sh streams it after the VM is up"
    [ "$ACTION" = "demo-app-only" ] && exit 1
    exit 0
  fi
done

run_demo_app() {
  log "demo-app FAULT_MODE=$FAULT_MODE"
  docker rm -f demo-app >/dev/null 2>&1 || true
  # memory == memory-swap so a leak hits the limit and is OOM-killed instead of swapping.
  docker run -d --name demo-app --network lab --restart unless-stopped \
    --memory 128m --memory-swap 128m --cpus 0.25 --pids-limit 64 \
    --read-only --cap-drop ALL --security-opt no-new-privileges \
    -p 127.0.0.1:8080:8080 \
    -e FAULT_MODE="$FAULT_MODE" \
    "$IMG_APP" serve >/dev/null
}

docker network inspect lab >/dev/null 2>&1 || docker network create lab >/dev/null

if [ "$ACTION" = "demo-app-only" ]; then
  run_demo_app
  exit 0
fi

# ---- one-time host setup ---------------------------------------------------------------
# 1 GB of RAM is tight for Grafana + Prometheus. A swap file keeps the host from OOM-ing.
if ! swapon --show | grep -q "$LAB/swapfile"; then
  if [ ! -f "$LAB/swapfile" ]; then
    fallocate -l 1G "$LAB/swapfile" && chmod 600 "$LAB/swapfile" && mkswap "$LAB/swapfile" >/dev/null
  fi
  swapon "$LAB/swapfile" || log "warning: could not enable swap"
fi

mkdir -p "$LAB/grafana-data" "$LAB/prometheus-data"
chown 472:0 "$LAB/grafana-data"
chown 65534:65534 "$LAB/prometheus-data"

# ---- admin password from Secret Manager into a root-only file on the persistent disk ---------
# It lives under /var/lib/lab, not /run: /run is empty after every reboot, and Docker restarts
# Grafana (restart policy) before this script runs. If the bind-mount source is missing, Docker
# silently creates a DIRECTORY there and Grafana fails to start. A file that persists across
# boots, replaced atomically below, removes that race. Mode 0400, owned by Grafana's UID 472.
SECRETS="$LAB/secrets"
PWFILE="$SECRETS/admin-password"
mkdir -p "$SECRETS" && chmod 700 "$SECRETS"
[ -d "$PWFILE" ] && rm -rf "$PWFILE"   # repair a directory left by an earlier boot
TOKEN="$(md instance/service-accounts/default/token | sed -n 's/.*"access_token" *: *"\([^"]*\)".*/\1/p')"
[ -n "$TOKEN" ] || { echo "could not get an access token" >&2; exit 1; }
SECRET_JSON="$(curl -fsS -H "Authorization: Bearer $TOKEN" \
  "https://secretmanager.googleapis.com/v1/projects/$PROJECT/secrets/$ADMIN_SECRET/versions/latest:access")"
TMPPW="$(mktemp "$SECRETS/.pw.XXXXXX")"
printf '%s' "$SECRET_JSON" | sed -n 's/.*"data" *: *"\([^"]*\)".*/\1/p' | base64 -d > "$TMPPW"
[ -s "$TMPPW" ] || { rm -f "$TMPPW"; echo "admin password is empty" >&2; exit 1; }
chown 472:0 "$TMPPW" && chmod 400 "$TMPPW"
mv -f "$TMPPW" "$PWFILE"
unset TOKEN SECRET_JSON

# ---- containers --------------------------------------------------------------------------
docker rm -f prometheus grafana loadgen >/dev/null 2>&1 || true

log "prometheus"
docker run -d --name prometheus --network lab --restart unless-stopped \
  --memory 220m --cpus 0.4 --pids-limit 100 \
  --read-only --cap-drop ALL --security-opt no-new-privileges --user 65534:65534 \
  -p 127.0.0.1:9090:9090 \
  -v "$LAB/prometheus-data:/prometheus" \
  "$IMG_PROM" \
  --config.file=/etc/prometheus/prometheus.yml \
  --storage.tsdb.path=/prometheus \
  --storage.tsdb.retention.time=24h \
  --storage.tsdb.retention.size=2GB >/dev/null

run_demo_app

log "loadgen"
docker run -d --name loadgen --network lab --restart unless-stopped \
  --memory 48m --memory-swap 48m --cpus 0.2 --pids-limit 32 \
  --read-only --cap-drop ALL --security-opt no-new-privileges \
  -e TARGET_URL=http://demo-app:8080 -e RATE_RPS=10 -e WORKERS=4 \
  "$IMG_APP" loadgen >/dev/null

log "grafana"
# Port 3000 is published on the VM's internal address only. The VM has no external IP and
# the firewall admits only Google's IAP range (35.235.240.0/20), so the way in is an IAP tunnel.
docker run -d --name grafana --network lab --restart unless-stopped \
  --memory 320m --cpus 0.5 --pids-limit 200 \
  --read-only --tmpfs /tmp --cap-drop ALL --security-opt no-new-privileges --user 472:0 \
  -p 3000:3000 \
  -v "$LAB/grafana-data:/var/lib/grafana" \
  --mount type=bind,source="$PWFILE",target=/run/secrets/admin-password,readonly \
  -e GF_SECURITY_ADMIN_USER=admin \
  -e GF_SECURITY_ADMIN_PASSWORD__FILE=/run/secrets/admin-password \
  "$IMG_GRAFANA" >/dev/null

# GF_SECURITY_ADMIN_PASSWORD__FILE only applies when the admin user is first created, so
# reset it to the current secret on every boot. Secret Manager stays the source of truth.
for _ in $(seq 1 60); do
  docker exec grafana wget -q -O /dev/null http://127.0.0.1:3000/api/health 2>/dev/null && break
  sleep 2
done
docker exec grafana grafana cli admin reset-admin-password "$(cat "$PWFILE")" >/dev/null 2>&1 \
  || log "warning: admin password reset failed; check 'docker logs grafana'"

log "done"
