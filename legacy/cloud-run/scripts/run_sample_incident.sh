#!/usr/bin/env bash
set -euo pipefail

: "${DEMO_URL:?DEMO_URL is required}"
: "${PROMETHEUS_URL:?PROMETHEUS_URL is required}"

DEMO_URL="${DEMO_URL%/}"
PROMETHEUS_URL="${PROMETHEUS_URL%/}"
KEEPER_PID=""

set_phase() {
  local phase="$1" latency_ms="$2" error_rate="$3"
  curl --fail --silent --show-error --get \
    --data-urlencode "phase=${phase}" \
    --data-urlencode "latency_ms=${latency_ms}" \
    --data-urlencode "error_rate=${error_rate}" \
    "${DEMO_URL}/inject" >/dev/null
}

generate_requests() {
  local count="$1" i status
  for ((i = 0; i < count; i++)); do
    status="$(curl --silent --show-error --output /dev/null \
      --write-out '%{http_code}' --max-time 30 "${DEMO_URL}/")"
    if [[ "$status" != "200" && "$status" != "500" ]]; then
      echo "Demo returned unexpected HTTP ${status}." >&2
      return 1
    fi
  done
}

stop_keeper() {
  if [[ -n "$KEEPER_PID" ]]; then
    kill "$KEEPER_PID" 2>/dev/null || true
    wait "$KEEPER_PID" 2>/dev/null || true
  fi
}
cleanup() {
  set_phase recovery 20 0 >/dev/null 2>&1 || true
  stop_keeper
}
trap cleanup EXIT

until curl --fail --silent --show-error --max-time 10 "${PROMETHEUS_URL}/-/ready" >/dev/null; do
  sleep 5
done

(
  while true; do
    curl --fail --silent --show-error --max-time 10 "${PROMETHEUS_URL}/-/ready" >/dev/null || true
    sleep 10
  done
) &
KEEPER_PID="$!"

set_phase baseline 20 0
generate_requests 80
sleep 20

set_phase incident 350 10
generate_requests 100
sleep 20

set_phase recovery 20 0
generate_requests 40
sleep 20

query_response="$(curl --fail --silent --show-error --get \
  --data-urlencode 'query=sum by (phase,status) (demo_incident_requests_total{scenario="payment-api-latency"})' \
  "${PROMETHEUS_URL}/api/v1/query")"

python3 -c '
import json, sys
payload = json.loads(sys.stdin.read())
if payload.get("status") != "success":
    raise SystemExit("Prometheus query did not succeed")
observed = {
    (item["metric"].get("phase"), item["metric"].get("status")): float(item["value"][1])
    for item in payload["data"]["result"]
}
required = {
    ("baseline", "200"): 1,
    ("incident", "500"): 1,
    ("incident", "200"): 1,
    ("recovery", "200"): 1,
}
missing = [key for key, minimum in required.items() if observed.get(key, 0) < minimum]
if missing:
    raise SystemExit(f"Prometheus has not captured expected incident series: {missing}; observed={observed}")
print("Prometheus captured live incident request counters:")
for key in sorted(required):
    print(f"  phase={key[0]} status={key[1]} requests={int(observed[key])}")
' <<<"$query_response"
