#!/usr/bin/env bash
set -euo pipefail

# Idempotent Auto-Triage & Remediation script for lab-vm (e2-micro).
# Usage:
#   ./remediate.sh --incident A|B [--triage-only] [--dry-run] [--yes]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INCIDENT=""
TRIAGE_ONLY=false
DRY_RUN=false
AUTO_YES=false

usage() {
  cat <<USAGE
Usage: $(basename "$0") --incident A|B [OPTIONS]

Options:
  --incident A|B   Incident scenario to triage/remediate (required: A or B)
  --triage-only    Collect diagnostics and exit without mutating containers
  --dry-run        Print planned remediation actions without executing them
  --yes            Skip interactive confirmation prompt
  -h, --help       Show this help message
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --incident)
      INCIDENT="${2:-}"
      shift 2
      ;;
    --triage-only)
      TRIAGE_ONLY=true
      shift
      ;;
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    --yes)
      AUTO_YES=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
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

TIMESTAMP="$(date -u +%Y%m%dT%H%M%SZ)"
REPORT_FILE="/tmp/incident-triage-${INCIDENT}-${TIMESTAMP}.txt"

echo "=== [1/3] Auto-Triage: ${INCIDENT_LABEL} (${TIMESTAMP}) ==="

{
  echo "Incident Triage Report"
  echo "======================"
  echo "Incident  : ${INCIDENT_LABEL}"
  echo "Timestamp : ${TIMESTAMP}"
  echo "Host      : $(hostname)"
  echo ""

  echo "--- Container Status (docker ps) ---"
  if command -v docker >/dev/null 2>&1; then
    docker ps -a --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}" || true
    echo ""
    echo "--- Resource Snapshot (docker stats --no-stream) ---"
    docker stats --no-stream --format "table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.MemPerc}}" || true
    echo ""
    echo "--- demo-app Inspect (RestartCount / OOMKilled / FAULT_MODE) ---"
    docker inspect demo-app --format 'State={{.State.Status}} RestartCount={{.RestartCount}} OOMKilled={{.State.OOMKilled}} Env={{.Config.Env}}' 2>/dev/null || echo "demo-app container not found"
    echo ""
    echo "--- demo-app Logs (last 50 lines) ---"
    docker logs --tail 50 demo-app 2>&1 || true
  else
    echo "docker CLI not available on this host."
  fi

  echo ""
  echo "--- Prometheus Target Health ---"
  curl -fsS --max-time 5 "http://127.0.0.1:9090/api/v1/query?query=up" 2>/dev/null || echo "Prometheus unreachable on 127.0.0.1:9090"
  echo ""
} | tee "${REPORT_FILE}"

echo "Saved triage bundle to: ${REPORT_FILE}"

if [[ "${TRIAGE_ONLY}" == "true" ]]; then
  echo "=== Triage-only mode enabled; skipping remediation ==="
  exit 0
fi

echo ""
echo "=== [2/3] Remediation Plan: Reset demo-app FAULT_MODE=none ==="

if [[ "${DRY_RUN}" == "true" ]]; then
  echo "[DRY-RUN] Would execute: ${SCRIPT_DIR}/vm-incident.sh none"
  echo "[DRY-RUN] Would poll http://127.0.0.1:8080/health until HTTP 200"
  echo "[DRY-RUN] Would verify Prometheus target up == 1 on http://127.0.0.1:9090"
  exit 0
fi

if [[ "${AUTO_YES}" != "true" ]]; then
  read -r -p "Proceed with resetting demo-app to FAULT_MODE=none? [y/N]: " REPLY
  if [[ ! "${REPLY}" =~ ^[Yy]$ ]]; then
    echo "Aborted by operator."
    exit 1
  fi
fi

if [[ ! -x "${SCRIPT_DIR}/vm-incident.sh" ]]; then
  echo "ERROR: Expected executable ${SCRIPT_DIR}/vm-incident.sh not found." >&2
  exit 1
fi

"${SCRIPT_DIR}/vm-incident.sh" none

echo ""
echo "=== [3/3] Post-Remediation Verification ==="

HEALTH_OK=false
for i in $(seq 1 15); do
  HTTP_CODE="$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 http://127.0.0.1:8080/health || true)"
  if [[ "${HTTP_CODE}" == "200" ]]; then
    echo "OK: demo-app /health returned HTTP 200 (attempt ${i}/15)"
    HEALTH_OK=true
    break
  fi
  sleep 2
done

if [[ "${HEALTH_OK}" != "true" ]]; then
  echo "ERROR: demo-app /health did not return HTTP 200 within 30s." >&2
  exit 1
fi

PROM_UP="$(curl -fsS --max-time 5 'http://127.0.0.1:9090/api/v1/query?query=up%7Bjob%3D%22demo-app%22%7D' 2>/dev/null || true)"
if echo "${PROM_UP}" | grep -q '"1"'; then
  echo "OK: Prometheus target up == 1 confirmed."
else
  echo "WARN: Prometheus target did not yet report up == 1 (scrape interval may still be catching up): ${PROM_UP}"
fi

echo "=== Remediation complete for ${INCIDENT_LABEL} ==="
