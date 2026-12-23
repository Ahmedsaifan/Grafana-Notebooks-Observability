#!/usr/bin/env bash
# Export every Grafana Notebook to JSON files so investigations survive teardown.
#
# Notebooks live in Grafana's database (/var/lib/lab/grafana-data on the VM), so deleting a
# notebook or running deploy/gcp-vm/teardown-vm.sh destroys them. Run this first.
#
# Needs: curl, python3, a reachable Grafana (the IAP tunnel to localhost:3000, see
# docs/gcp-vm-lab.md) and a service-account token with the notebooks:read action (Viewer
# role is enough).
#   export GRAFANA_TOKEN=glsa_...        # never put the token on the command line
#
# Uses the Notebooks HTTP API, which is public preview (v2beta1) and may change.
set -euo pipefail

GRAFANA_URL="${GRAFANA_URL:-http://localhost:3000}"
NAMESPACE="${GRAFANA_API_NAMESPACE:-default}"
API_VERSION="v2beta1"
OUT_DIR=""
PAGE_SIZE=50

usage() {
  cat <<EOF
Usage: $(basename "$0") [--url URL] [--namespace NS] [--out DIR]

  --url        Grafana base URL (default: $GRAFANA_URL, or env GRAFANA_URL)
  --namespace  API namespace (default: $NAMESPACE; env GRAFANA_API_NAMESPACE)
  --out        output directory (default: docs/notebooks/exports in the repo)

Environment: GRAFANA_TOKEN (required)
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --url) GRAFANA_URL="${2:?--url needs a value}"; shift ;;
    --namespace) NAMESPACE="${2:?--namespace needs a value}"; shift ;;
    --out) OUT_DIR="${2:?--out needs a value}"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

: "${GRAFANA_TOKEN:?Set GRAFANA_TOKEN to a service-account token (see the header of this script)}"
command -v curl >/dev/null || { echo "curl not found" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 not found" >&2; exit 1; }

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${OUT_DIR:-$REPO_ROOT/docs/notebooks/exports}"
BASE="${GRAFANA_URL%/}/apis/dashboard.grafana.app/${API_VERSION}/namespaces/${NAMESPACE}/notebooks"

# The token goes to curl through stdin (-K -), so it never appears in the process list.
api() {
  local url="$1" out
  out="$(mktemp)"
  local code
  code="$(printf 'header = "Authorization: Bearer %s"\n' "$GRAFANA_TOKEN" \
    | curl -sS -K - -H 'Accept: application/json' --max-time 30 -o "$out" -w '%{http_code}' "$url")" \
    || { rm -f "$out"; echo "Could not reach $url" >&2; return 1; }
  case "$code" in
    200) cat "$out"; rm -f "$out" ;;
    401|403) rm -f "$out"
      echo "HTTP $code from Grafana. Check the token, its role, and that the dashboard.notebooks feature toggle is on (the API returns 403 when it is off)." >&2
      return 1 ;;
    *) echo "HTTP $code from $url" >&2; head -c 400 "$out" >&2; echo >&2; rm -f "$out"; return 1 ;;
  esac
}

mkdir -p "$OUT_DIR"
STAMP="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo "Exporting notebooks from $GRAFANA_URL (namespace $NAMESPACE) to $OUT_DIR"

# ---- list (follows the continue token) ---------------------------------------------------
NAMES=()
CONTINUE=""
while :; do
  URL="${BASE}?limit=${PAGE_SIZE}"
  [[ -n "$CONTINUE" ]] && URL="${URL}&continue=${CONTINUE}"
  PAGE="$(api "$URL")"
  # prints: first line = continue token (may be empty); then one notebook name per line
  PARSED="$(python3 -I -c '
import json, sys
d = json.load(sys.stdin)
print((d.get("metadata") or {}).get("continue", ""))
for item in d.get("items") or []:
    name = (item.get("metadata") or {}).get("name")
    if name:
        print(name)
' <<<"$PAGE")"
  CONTINUE="$(head -n1 <<<"$PARSED")"
  while IFS= read -r line; do [[ -n "$line" ]] && NAMES+=("$line"); done < <(tail -n +2 <<<"$PARSED")
  [[ -n "$CONTINUE" ]] || break
done

if [[ "${#NAMES[@]}" -eq 0 ]]; then
  echo "No notebooks found."
  exit 0
fi

# ---- fetch each notebook ------------------------------------------------------------------
COUNT=0
SUSPECT=0
for name in "${NAMES[@]}"; do
  # Names come from the server: allow only safe file-name characters.
  if [[ ! "$name" =~ ^[A-Za-z0-9._-]+$ ]]; then
    echo "Skipping notebook with unexpected name: $name" >&2
    continue
  fi
  FILE="$OUT_DIR/${name}.json"
  BODY="$(api "${BASE}/${name}")"
  python3 -I -c 'import json,sys; print(json.dumps(json.load(sys.stdin), indent=2, sort_keys=True))' <<<"$BODY" > "$FILE"
  COUNT=$((COUNT + 1))
  echo "  saved ${name}.json"
  # Anyone who can open a notebook can read its text cells: warn before it is committed.
  if grep -qiE '(password|passwd|secret|api[_-]?key|authorization|bearer |glsa_|private key)' "$FILE"; then
    echo "  WARNING: ${name}.json contains text that looks like a credential. Review it before committing." >&2
    SUSPECT=$((SUSPECT + 1))
  fi
done

printf 'Exported %s notebook(s) at %s\n' "$COUNT" "$STAMP"
if [[ "$SUSPECT" -gt 0 ]]; then
  echo "$SUSPECT file(s) need review for credentials before 'git add'." >&2
  exit 3
fi
