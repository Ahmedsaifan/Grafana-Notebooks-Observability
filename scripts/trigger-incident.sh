#!/usr/bin/env bash
# Start a fault scenario in demo-app, print the exact UTC incident window and the PromQL
# queries to paste into a Grafana 13.3 Notebook.
#
#   Scenario A: memory leak  -> OOMKilled -> CrashLoopBackOff
#   Scenario B: HTTP 500 spike + artificial latency
#
# The fault is switched off again when the duration ends, or on Ctrl-C / error, unless
# --no-revert is given.
set -euo pipefail

NAMESPACE="${NAMESPACE:-workloads}"
DEPLOYMENT="${DEPLOYMENT:-demo-app}"
DURATION=600
REVERT=1
SAVE=0
CONTEXT=""
SCENARIO=""

usage() {
  cat <<EOF
Usage: $(basename "$0") <A|B> [options]

  A    memory leak (OOMKilled / CrashLoopBackOff)
  B    HTTP 500 spike + latency

Options:
  --duration SECONDS   how long the fault stays active (default: $DURATION)
  --no-revert          leave the fault running when the script exits
  --save               also write the report to docs/notebooks/incident-<scenario>-<time>.md
  --context NAME       kubectl context to use
  -h, --help           show this help

Environment: NAMESPACE (default workloads), DEPLOYMENT (default demo-app)
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    A|a) SCENARIO=A ;;
    B|b) SCENARIO=B ;;
    --duration) DURATION="${2:?--duration needs a value}"; shift ;;
    --no-revert) REVERT=0 ;;
    --save) SAVE=1 ;;
    --context) CONTEXT="${2:?--context needs a value}"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

[[ -n "$SCENARIO" ]] || { usage >&2; exit 2; }
[[ "$DURATION" =~ ^[0-9]+$ && "$DURATION" -gt 0 ]] || { echo "--duration must be a positive integer" >&2; exit 2; }
command -v kubectl >/dev/null || { echo "kubectl not found" >&2; exit 1; }

KC=(kubectl)
[[ -n "$CONTEXT" ]] && KC+=(--context "$CONTEXT")

# GNU date (Linux, SSM host) and BSD date (macOS) both supported.
fmt_utc() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ; }
now_epoch() { date -u +%s; }

# ---- preflight --------------------------------------------------------------------------
"${KC[@]}" -n "$NAMESPACE" get deployment "$DEPLOYMENT" >/dev/null 2>&1 \
  || { echo "Deployment $NAMESPACE/$DEPLOYMENT not found. Deploy it first: kubectl apply -k demo-app/k8s" >&2; exit 1; }

CURRENT_MODE="$("${KC[@]}" -n "$NAMESPACE" get deployment "$DEPLOYMENT" \
  -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="FAULT_MODE")].value}')"
if [[ -n "$CURRENT_MODE" && "$CURRENT_MODE" != "none" ]]; then
  echo "A fault is already active (FAULT_MODE=$CURRENT_MODE). Revert it first:" >&2
  echo "  kubectl -n $NAMESPACE set env deployment/$DEPLOYMENT FAULT_MODE=none" >&2
  exit 1
fi

# ---- PromQL -----------------------------------------------------------------------------
queries_text() {
  if [[ "$SCENARIO" == "A" ]]; then
    cat <<'EOF'
Scenario A: memory leak -> OOMKilled -> CrashLoopBackOff

1. Memory climbing towards the limit (bytes)
   process_resident_memory_bytes{job="demo-app"}

2. Memory as a fraction of the container limit
   process_resident_memory_bytes{job="demo-app"} / demo_app_memory_limit_bytes{job="demo-app"}

3. Container restarts (kube-state-metrics)
   kube_pod_container_status_restarts_total{namespace="workloads",container="demo-app"}

4. Last termination reason was OOMKilled (1 = yes)
   kube_pod_container_status_last_terminated_reason{namespace="workloads",container="demo-app",reason="OOMKilled"}

5. Pod is in CrashLoopBackOff (1 = yes)
   kube_pod_container_status_waiting_reason{namespace="workloads",container="demo-app",reason="CrashLoopBackOff"}

6. Scrape target health (0 while the pod is down)
   up{job="demo-app"}

7. Process restarts seen by the app itself, last 10 minutes
   changes(process_start_time_seconds{job="demo-app"}[10m])
EOF
  else
    cat <<'EOF'
Scenario B: HTTP 500 spike + artificial latency

1. Request rate (req/s)
   sum(rate(http_requests_total{job="demo-app"}[1m]))

2. 5xx error rate (req/s)
   sum(rate(http_requests_total{job="demo-app",status=~"5.."}[1m]))

3. 5xx error ratio (0 to 1)
   sum(rate(http_requests_total{job="demo-app",status=~"5.."}[1m])) / sum(rate(http_requests_total{job="demo-app"}[1m]))

4. p95 latency (seconds)
   histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket{job="demo-app"}[1m])))

5. p50 latency (seconds), for comparison
   histogram_quantile(0.50, sum by (le) (rate(http_request_duration_seconds_bucket{job="demo-app"}[1m])))

6. Share of requests faster than 500 ms
   sum(rate(http_request_duration_seconds_bucket{job="demo-app",le="0.5"}[1m])) / sum(rate(http_request_duration_seconds_count{job="demo-app"}[1m]))

7. Ruling out memory (should stay flat)
   process_resident_memory_bytes{job="demo-app"}

8. Fault marker: which mode is the running process in
   demo_app_fault_active{job="demo-app"} == 1
EOF
  fi
}

# ---- fault apply / revert ---------------------------------------------------------------
FAULT_ACTIVE=0
FINISHED=0
START_EPOCH=0
END_EPOCH=0

apply_fault() {
  if [[ "$SCENARIO" == "A" ]]; then
    "${KC[@]}" -n "$NAMESPACE" set env "deployment/$DEPLOYMENT" \
      FAULT_MODE=memory_leak LEAK_MB_PER_SEC=2 >/dev/null
  else
    "${KC[@]}" -n "$NAMESPACE" set env "deployment/$DEPLOYMENT" \
      FAULT_MODE=errors_latency ERROR_RATE=0.4 LATENCY_MS=800 LATENCY_JITTER_MS=300 >/dev/null
  fi
}

revert_fault() {
  "${KC[@]}" -n "$NAMESPACE" set env "deployment/$DEPLOYMENT" FAULT_MODE=none >/dev/null
}

report_text() {
  local from to
  from=$((START_EPOCH - 300))
  if [[ "$REVERT" -eq 1 ]]; then to=$((END_EPOCH + 600)); else to=$(now_epoch); fi
  echo "Incident window (UTC)"
  echo "  Scenario : $SCENARIO"
  echo "  Start    : $(fmt_utc "$START_EPOCH")  (fault applied)"
  if [[ "$REVERT" -eq 1 ]]; then
    echo "  End      : $(fmt_utc "$END_EPOCH")  (fault reverted)"
    echo "  Duration : $((END_EPOCH - START_EPOCH))s"
  else
    echo "  End      : not reverted. Revert with:"
    echo "             kubectl -n $NAMESPACE set env deployment/$DEPLOYMENT FAULT_MODE=none"
  fi
  echo
  echo "Notebook time range (5 min before start, 10 min after end)"
  echo "  From : $(fmt_utc "$from")   (epoch ms $((from * 1000)))"
  echo "  To   : $(fmt_utc "$to")   (epoch ms $((to * 1000)))"
  echo
  echo "Notebook skeleton: write the question first, then one PromQL cell per query"
  echo "below, each followed by what it shows, then the conclusion."
  echo
  queries_text
}

finish() {
  local code=$?
  trap - EXIT INT TERM
  [[ "$FAULT_ACTIVE" -eq 1 && "$FINISHED" -eq 0 ]] || exit "$code"
  FINISHED=1
  echo
  if [[ "$REVERT" -eq 1 ]]; then
    echo "Reverting fault..."
    if revert_fault; then
      END_EPOCH=$(now_epoch)
      "${KC[@]}" -n "$NAMESPACE" rollout status "deployment/$DEPLOYMENT" --timeout=180s || \
        echo "Warning: rollout did not finish within 180s; check: kubectl -n $NAMESPACE get pods" >&2
    else
      echo "FAILED to revert. Run: kubectl -n $NAMESPACE set env deployment/$DEPLOYMENT FAULT_MODE=none" >&2
      END_EPOCH=$(now_epoch)
    fi
  fi
  echo
  echo "================================================================"
  local report
  report="$(report_text)"
  echo "$report"
  if [[ "$SAVE" -eq 1 ]]; then
    local dir file
    dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/docs/notebooks"
    mkdir -p "$dir"
    file="$dir/incident-${SCENARIO}-$(fmt_utc "$START_EPOCH" | tr -d ':-').md"
    { echo '```text'; echo "$report"; echo '```'; } > "$file"
    echo
    echo "Saved: $file"
  fi
  exit "$code"
}

# ---- run --------------------------------------------------------------------------------
trap finish EXIT
trap 'exit 130' INT TERM

echo "Applying Scenario $SCENARIO to $NAMESPACE/$DEPLOYMENT for ${DURATION}s..."
apply_fault
FAULT_ACTIVE=1
START_EPOCH=$(now_epoch)

echo
echo "INCIDENT STARTED at $(fmt_utc "$START_EPOCH") UTC"
echo
echo "Open Grafana (scripts/port-forward.sh), create a Notebook, and use these queries."
echo "Prometheus scrapes every 15s, so allow about a minute for the first data."
echo
queries_text
echo

if [[ "$SCENARIO" == "B" ]]; then
  "${KC[@]}" -n "$NAMESPACE" rollout status "deployment/$DEPLOYMENT" --timeout=120s >/dev/null || \
    echo "Warning: demo-app was slow to become Ready with the fault applied." >&2
else
  echo "Expect OOMKilled about a minute after the pod starts, then CrashLoopBackOff"
  echo "after a few restarts."
fi

ELAPSED=0
while [[ "$ELAPSED" -lt "$DURATION" ]]; do
  STEP=30
  [[ $((DURATION - ELAPSED)) -lt $STEP ]] && STEP=$((DURATION - ELAPSED))
  sleep "$STEP"
  ELAPSED=$((ELAPSED + STEP))
  printf '[%s UTC] +%ss  ' "$(fmt_utc "$(now_epoch)")" "$ELAPSED"
  "${KC[@]}" -n "$NAMESPACE" get pods -l "app.kubernetes.io/name=$DEPLOYMENT" --no-headers 2>/dev/null \
    | awk '{printf "%s %s %s restarts=%s  ", $1, $2, $3, $4}' || true
  echo
done
