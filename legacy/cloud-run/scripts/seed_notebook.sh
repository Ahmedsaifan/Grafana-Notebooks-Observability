#!/usr/bin/env bash
set -euo pipefail

: "${GRAFANA_URL:?GRAFANA_URL is required}"
: "${GRAFANA_ADMIN_PASSWORD:?GRAFANA_ADMIN_PASSWORD is required}"

NOTEBOOK_FILE="${1:-docs/notebooks/payment-api-latency-incident.json}"
API_URL="${GRAFANA_URL%/}/apis/dashboard.grafana.app/v2beta1/namespaces/default/notebooks"
AUTH="admin:${GRAFANA_ADMIN_PASSWORD}"

if [[ ! -f "$NOTEBOOK_FILE" ]]; then
  echo "Notebook file not found: $NOTEBOOK_FILE" >&2
  exit 1
fi

attempt=0
until [[ "$(curl --silent --show-error --output /dev/null --write-out '%{http_code}' \
  --user "$AUTH" "${GRAFANA_URL%/}/api/health" || true)" == "200" ]]; do
  attempt=$((attempt + 1))
  if (( attempt >= 30 )); then
    echo "Grafana did not become healthy in time." >&2
    exit 1
  fi
  sleep 5
done

existing_status="$(curl --silent --show-error --output /dev/null --write-out '%{http_code}' \
  --user "$AUTH" "${API_URL}/payment-api-latency-incident")"
case "$existing_status" in
  200)
    echo "Sample incident notebook already exists."
    exit 0
    ;;
  404)
    ;;
  *)
    echo "Could not check for the sample notebook (HTTP ${existing_status})." >&2
    exit 1
    ;;
esac

response_file="$(mktemp)"
trap 'rm -f "$response_file"' EXIT
create_status="$(curl --silent --show-error \
  --user "$AUTH" \
  --header 'Content-Type: application/json' \
  --data-binary "@${NOTEBOOK_FILE}" \
  --output "$response_file" \
  --write-out '%{http_code}' \
  "$API_URL")"

case "$create_status" in
  200|201)
    echo "Sample payment API incident notebook created."
    ;;
  *)
    echo "Notebook creation failed (HTTP ${create_status}):" >&2
    cat "$response_file" >&2
    exit 1
    ;;
esac
