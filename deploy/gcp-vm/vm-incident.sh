#!/usr/bin/env bash
# Start an incident scenario on the lab VM, print the exact UTC window and the PromQL to
# paste into a Grafana Notebook, then revert. Run from Cloud Shell or Git Bash.
#   deploy/gcp-vm/vm-incident.sh A [--duration 600]    # memory leak -> OOMKilled restart loop
#   deploy/gcp-vm/vm-incident.sh B [--duration 600]    # 5xx spike + latency
#   deploy/gcp-vm/vm-incident.sh none                  # clear any fault
set -euo pipefail

PROJECT_ID="${PROJECT_ID:-$(gcloud config get-value project 2>/dev/null)}"
[ -n "$PROJECT_ID" ] || { echo "No project set. Run: gcloud config set project psychic-expanse-250307" >&2; exit 1; }
ZONE="${ZONE:-us-central1-a}"
VM_NAME="${VM_NAME:-lab-vm}"
DURATION=600

usage() { sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }
[ $# -ge 1 ] || usage 2
SCEN="$1"; shift
while [ $# -gt 0 ]; do
  case "$1" in
    --duration) DURATION="${2:?--duration needs seconds}"; shift ;;
    -h|--help) usage 0 ;;
    *) echo "unknown argument: $1" >&2; usage 2 ;;
  esac
  shift
done
[[ "$DURATION" =~ ^[0-9]+$ ]] && [ "$DURATION" -ge 60 ] && [ "$DURATION" -le 3600 ] || { echo "--duration must be 60-3600 seconds" >&2; exit 2; }

case "$SCEN" in
  A|a) MODE=memory_leak ;;
  B|b) MODE=errors_latency ;;
  none) MODE=none ;;
  *) echo "scenario must be A, B or none" >&2; exit 2 ;;
esac

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
remote() {  # stream startup.sh to the VM and run only the demo-app step
  gcloud compute ssh "$VM_NAME" --zone "$ZONE" --project "$PROJECT_ID" --tunnel-through-iap --quiet \
    --command "sudo bash -s -- demo-app-only $1" < "$HERE/startup.sh"
}

if [ "$MODE" = none ]; then remote none; echo "Fault cleared."; exit 0; fi

REVERTED=1  # nothing to revert until the fault has actually started
revert() {
  [ "$REVERTED" = 1 ] && return; REVERTED=1
  echo; echo "Reverting to a healthy demo-app..."
  remote none || echo "REVERT FAILED. Run: $0 none" >&2
}
trap revert EXIT
trap 'exit 130' INT TERM

START="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
remote "$MODE"
REVERTED=0
echo "Scenario $SCEN ($MODE) started at $START UTC. Holding for ${DURATION}s (Ctrl-C reverts early)."
sleep "$DURATION"
END="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
revert

cat <<EOT

=== Incident window (absolute, UTC) ===
  from: $START
  to:   $END
Set this window on the Notebook, then add one PromQL cell per query. The 24h retention means
the data is gone about a day later: export the notebook first (scripts/export-notebooks.sh).

=== PromQL ===
Is the target up / how often did the process restart? (Scenario A)
  up{job="demo-app"}
  changes(process_start_time_seconds{job="demo-app"}[5m])
Memory against the limit (Scenario A)
  process_resident_memory_bytes{job="demo-app"}
  demo_app_memory_limit_bytes{job="demo-app"}
Error ratio (Scenario B)
  sum(rate(http_requests_total{job="demo-app",status=~"5.."}[1m])) / sum(rate(http_requests_total{job="demo-app"}[1m]))
Latency (Scenario B)
  histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket{job="demo-app"}[1m])))
  histogram_quantile(0.50, sum by (le) (rate(http_request_duration_seconds_bucket{job="demo-app"}[1m])))
Traffic
  sum(rate(http_requests_total{job="demo-app"}[1m]))
EOT
