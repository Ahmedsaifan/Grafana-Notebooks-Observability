#!/usr/bin/env bash
# Create the two lab incident notebooks (INC-A, INC-B) in a running Grafana 13.3.
#
# Run it where Grafana is reachable, for example on your PC with the IAP tunnel open:
#   gcloud compute start-iap-tunnel lab-vm 3000 --local-host-port=localhost:3000 --zone us-central1-a
# or in Cloud Shell through the same kind of tunnel.
#
# The admin password is read from Secret Manager (secret lab-grafana-admin-password)
# and is passed to curl on stdin, so it is never printed and never shows in `ps`.
# For tests you can set GRAFANA_ADMIN_PASSWORD instead of using Secret Manager.
#
# Usage:
#   deploy/gcp-vm/seed-notebooks.sh --dry-run   # validate the JSON, contact nothing
#   deploy/gcp-vm/seed-notebooks.sh             # create the notebooks
#
# Safe to re-run: a notebook that already exists is skipped, not overwritten.
# Notebooks are Grafana's public-preview feature and the v2beta1 API can change,
# so treat this script as best effort and check the result in the UI.
set -euo pipefail

GRAFANA_URL="${GRAFANA_URL:-http://localhost:3000}"
SECRET_NAME="${SECRET_NAME:-lab-grafana-admin-password}"
API_PATH="/apis/dashboard.grafana.app/v2beta1/namespaces/default/notebooks"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/notebooks"

DRY_RUN=0
case "${1:-}" in
  --dry-run) DRY_RUN=1 ;;
  "") ;;
  *) echo "Usage: $0 [--dry-run]" >&2; exit 2 ;;
esac

command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 1; }
command -v curl >/dev/null || { echo "curl is required" >&2; exit 1; }

shopt -s nullglob
FILES=("$DIR"/*.json)
[ "${#FILES[@]}" -gt 0 ] || { echo "No notebook JSON files in $DIR" >&2; exit 1; }

name_of() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["metadata"]["name"])' "$1"; }
title_of() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["spec"]["title"])' "$1"; }

# 1. Validate every file first, so a typo never leaves a half-seeded Grafana.
for f in "${FILES[@]}"; do
  n="$(name_of "$f")" || { echo "Invalid JSON or missing metadata.name: $f" >&2; exit 1; }
  echo "OK  $(basename "$f")  name=$n  title=\"$(title_of "$f")\""
done
if [ "$DRY_RUN" = 1 ]; then
  echo "Dry run: nothing was sent to $GRAFANA_URL"
  exit 0
fi

# 2. Get the password without printing it.
if [ -n "${GRAFANA_ADMIN_PASSWORD:-}" ]; then
  PW="$GRAFANA_ADMIN_PASSWORD"
else
  command -v gcloud >/dev/null || { echo "gcloud is required to read the secret" >&2; exit 1; }
  PROJECT_ARGS=(); [ -n "${PROJECT_ID:-}" ] && PROJECT_ARGS=(--project "$PROJECT_ID")
  PW="$(gcloud secrets versions access latest --secret "$SECRET_NAME" "${PROJECT_ARGS[@]}")" \
    || { echo "Could not read secret $SECRET_NAME (project set? permission?)" >&2; exit 1; }
fi
[ -n "$PW" ] || { echo "Admin password is empty" >&2; exit 1; }

# curl reads user:password from its config on stdin, not from the command line.
# Backslash and double quote are escaped for curl's config syntax.
PW_ESC="${PW//\\/\\\\}"; PW_ESC="${PW_ESC//\"/\\\"}"
unset PW
curl_auth() { curl -K - "$@" <<<"user = \"admin:${PW_ESC}\""; }

# 3. Grafana must be up.
code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$GRAFANA_URL/api/health" || true)"
[ "$code" = "200" ] || { echo "Grafana is not healthy at $GRAFANA_URL (HTTP $code). Is the tunnel open?" >&2; exit 1; }

# 4. Create each notebook unless it already exists.
RESP="$(mktemp)"; trap 'rm -f "$RESP"' EXIT
failed=0
for f in "${FILES[@]}"; do
  n="$(name_of "$f")"
  got="$(curl_auth -s -o /dev/null -w '%{http_code}' --max-time 20 "$GRAFANA_URL$API_PATH/$n" || true)"
  if [ "$got" = "200" ]; then
    echo "SKIP $n (already exists)"; continue
  fi
  post="$(curl_auth -s -o "$RESP" -w '%{http_code}' --max-time 30 \
    -H 'Content-Type: application/json' --data-binary @"$f" "$GRAFANA_URL$API_PATH" || true)"
  case "$post" in
    200|201) echo "CREATED $n (HTTP $post)" ;;
    409)     echo "SKIP $n (HTTP 409, already exists)" ;;
    *)       echo "FAILED $n (HTTP $post)" >&2; head -c 600 "$RESP" >&2; echo >&2; failed=1 ;;
  esac
done

[ "$failed" = 0 ] || exit 1
echo "Done. Open $GRAFANA_URL/notebooks and check both notebooks render."
