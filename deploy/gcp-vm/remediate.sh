#!/usr/bin/env bash
set -euo pipefail

# Idempotent Auto-Triage & Remediation script for lab-vm (e2-micro).
# Runs from Cloud Shell, Git Bash, or a GitHub Actions runner with gcloud + IAP SSH.
# Usage:
#   ./remediate.sh --incident A|B [--triage-only] [--dry-run] [--yes] [--timeout SECS]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ID="${PROJECT_ID:-$(gcloud config get-value project 2>/dev/null || true)}"
ZONE="${ZONE:-us-central1-a}"
VM_NAME="${VM_NAME:-lab-vm}"
INCIDENT=""
TRIAGE_ONLY=false
DRY_RUN=false
AUTO_YES=false
TIMEOUT=60

usage() {
  cat <<USAGE
Usage: $(basename "$0") --incident A|B [OPTIONS]

Options:
  --incident A|B    Incident scenario to triage/remediate (required: A or B)
  --triage-only     Collect diagnostics over IAP SSH and exit without mutating containers
  --dry-run         Print planned remediation actions without contacting the VM
  --yes             Skip interactive confirmation prompt
  --timeout SECS    Seconds to wait for /health == 200 after reset (default: 60)
  -h, --help        Show this help message
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --incident) INCIDENT="${2:-}"; shift 2 ;;
    --triage-only) TRIAGE_ONLY=true; shift ;;
    --dry-run) DRY_RUN=true; shift ;;
    --yes) AUTO_YES=true; shift ;;
    --timeout) TIMEOUT="${2:-60}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "ERROR: Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

case "${INCIDENT^^}" in
  A|INC-A|MEMORY_LEAK)
    INCIDENT="A"
    INCIDENT_LABEL="INC-A (memory_leak)"
    ;;
  B|INC-B|ERRORS_LATENCY)
    INCIDENT="B"
    INCIDENT_LABEL="INC-B (errors_latency)"
    ;;
  *)
    echo "ERROR: --incident A or --incident B is required." >&2
    usage >&2
    exit 2
    ;;
esac

[[ "${TIMEOUT}" =~ ^[0-9]+$ ]] && [[ "${TIMEOUT}" -ge 10 ]] || {
  echo "ERROR: --timeout must be an integer >= 10" >&2
  exit 2
}

TIMESTAMP="$(date -u +%Y%m%dT%H%M%SZ)"
REPORT_FILE="/tmp/incident-triage-${INCIDENT}-${TIMESTAMP}.txt"

echo "=== [1/3] Auto-Triage: ${INCIDENT_LABEL} (${TIMESTAMP}) ==="

if [[ "${DRY_RUN}" == "true" ]]; then
  echo "[DRY-RUN] Target VM : ${VM_NAME} (zone=${ZONE})"
  echo "[DRY-RUN] Would collect sudo docker ps, stats, inspect, container logs, and Prometheus metrics over IAP SSH"
  echo "[DRY-RUN] Would execute: ${SCRIPT_DIR}/vm-incident.sh none"
  echo "[DRY-RUN] Would poll http://127.0.0.1:8080/health until HTTP 200 (timeout ${TIMEOUT}s)"
  echo "[DRY-RUN] Would verify Prometheus targets up == 1"
  exit 0
fi

[[ -n "${PROJECT_ID}" ]] || {
  echo "ERROR: No GCP project set. Export PROJECT_ID or run: gcloud config set project <PROJECT_ID>" >&2
  exit 1
}

vm_ssh() {
  gcloud compute ssh "${VM_NAME}" \
    --zone="${ZONE}" \
    --project="${PROJECT_ID}" \
    --tunnel-through-iap \
    --quiet \
    --command="$1"
}

umask 077
{
  echo "Incident Triage Report"
  echo "======================"
  echo "Incident  : ${INCIDENT_LABEL}"
  echo "Timestamp : ${TIMESTAMP}"
  echo "Target VM : ${VM_NAME} (${ZONE})"
  echo ""

  vm_ssh '
    set -euo pipefail
    echo "--- Container Status (sudo docker ps -a) ---"
    sudo docker ps -a --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"
    echo ""
    echo "--- Resource Snapshot (sudo docker stats --no-stream) ---"
    sudo docker stats --no-stream --format "table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.MemPerc}}"
    echo ""
    echo "--- demo-app Inspect (State / RestartCount / OOMKilled / FAULT_MODE) ---"
    sudo docker inspect demo-app --format "State={{.State.Status}} RestartCount={{.RestartCount}} OOMKilled={{.State.OOMKilled}} Env={{.Config.Env}}"
    echo ""
    echo "--- Recent Container Logs (last 50 lines each) ---"
    for c in demo-app prometheus loadgen; do
      echo ">>> ${c} <<<"
      sudo docker logs --tail 50 "${c}" 2>&1 || true
    done
    echo ""
    echo "--- Prometheus Target Health ---"
    curl -fsS --max-time 5 "http://127.0.0.1:9090/api/v1/query?query=up" || echo "Prometheus unreachable"
    echo ""
    echo "--- Prometheus Active Alerts ---"
    curl -fsS --max-time 5 "http://127.0.0.1:9090/api/v1/alerts" || echo "Alerts endpoint unreachable"
  '
} | tee "${REPORT_FILE}"

echo "Saved triage bundle to: ${REPORT_FILE}"

if [[ "${TRIAGE_ONLY}" == "true" ]]; then
  echo "=== Triage-only mode enabled; skipping remediation ==="
  exit 0
fi

echo ""
echo "=== [2/3] Remediation Plan: Reset demo-app FAULT_MODE=none ==="

if [[ "${AUTO_YES}" != "true" ]]; then
  [[ -t 0 ]] || {
    echo "ERROR: Non-interactive shell detected; pass --yes to execute remediation." >&2
    exit 1
  }
  read -r -p "Proceed with resetting demo-app to FAULT_MODE=none? [y/N]: " REPLY
  if [[ ! "${REPLY}" =~ ^[Yy]$ ]]; then
    echo "Aborted by operator."
    exit 1
  fi
fi

[[ -x "${SCRIPT_DIR}/vm-incident.sh" ]] || {
  echo "ERROR: Expected executable ${SCRIPT_DIR}/vm-incident.sh not found." >&2
  exit 1
}

PROJECT_ID="${PROJECT_ID}" ZONE="${ZONE}" VM_NAME="${VM_NAME}" "${SCRIPT_DIR}/vm-incident.sh" none

echo ""
echo "=== [3/3] Post-Remediation Verification ==="

ATTEMPTS=$(( TIMEOUT / 2 ))
HEALTH_OK=false
for i in $(seq 1 "${ATTEMPTS}"); do
  HTTP_CODE="$(vm_ssh "curl -s -o /dev/null -w '%{http_code}' --max-time 3 http://127.0.0.1:8080/health || true")"
  if [[ "${HTTP_CODE}" == "200" ]]; then
    echo "OK: demo-app /health returned HTTP 200 (attempt ${i}/${ATTEMPTS})"
    HEALTH_OK=true
    break
  fi
  sleep 2
done

if [[ "${HEALTH_OK}" != "true" ]]; then
  echo "ERROR: demo-app /health did not return HTTP 200 within ${TIMEOUT}s." >&2
  exit 1
fi

PROM_UP="$(vm_ssh 'curl -fsS --max-time 5 "http://127.0.0.1:9090/api/v1/query?query=count(up%7Bjob%3D~%22demo-app%7Cprometheus%22%7D%20%3D%3D%201)" || true')"
if echo "${PROM_UP}" | grep -q '"2"'; then
  echo "OK: Both Prometheus targets (demo-app and prometheus) report up == 1."
else
  echo "WARN: Targets still catching up: ${PROM_UP}"
fi

echo "=== Remediation complete for ${INCIDENT_LABEL} ==="
