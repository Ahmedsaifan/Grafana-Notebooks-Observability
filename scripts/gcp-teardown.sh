#!/usr/bin/env bash
# Remove everything docs/gcp-free-tier-deploy.md creates in GCP, so nothing keeps billing.
#
# Deletes: the Cloud Run service, the Artifact Registry repository (and its images), the
# deploy/runtime service accounts and their IAM bindings, and the Workload Identity pool.
# Keeps (unless --delete-budget): the billing budget.
# Does NOT delete the project, enabled APIs, or the GitHub repository variables.
set -euo pipefail

export MSYS_NO_PATHCONV=1   # Git Bash on Windows: do not rewrite resource names

PROJECT_ID="${PROJECT_ID:-psychic-expanse-250307}"
REGION="${REGION:-us-central1}"
AR_REPO="${AR_REPO:-evidence-lab}"
SERVICE="${SERVICE:-evidence-lab-demo}"
RUNTIME_SA_NAME="${RUNTIME_SA_NAME:-evidence-lab-run}"
DEPLOY_SA_NAME="${DEPLOY_SA_NAME:-evidence-lab-deploy}"
POOL_ID="${POOL_ID:-gh-actions}"
PROVIDER_ID="${PROVIDER_ID:-github-oidc}"

ASSUME_YES=0
DRY_RUN=0
DELETE_BUDGET=0

usage() {
  cat <<EOF
Usage: $(basename "$0") [--dry-run] [--yes] [--delete-budget]

  --dry-run        print the commands, change nothing
  --yes            do not ask for confirmation
  --delete-budget  also delete the budget named free-tier-guard-<project>

Environment overrides: PROJECT_ID REGION AR_REPO SERVICE RUNTIME_SA_NAME DEPLOY_SA_NAME POOL_ID PROVIDER_ID
Current project: $PROJECT_ID  region: $REGION
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --yes) ASSUME_YES=1 ;;
    --delete-budget) DELETE_BUDGET=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

command -v gcloud >/dev/null || { echo "gcloud not found" >&2; exit 1; }

RUNTIME_SA="${RUNTIME_SA_NAME}@${PROJECT_ID}.iam.gserviceaccount.com"
DEPLOY_SA="${DEPLOY_SA_NAME}@${PROJECT_ID}.iam.gserviceaccount.com"

# Runs a command; in dry-run it only prints it. Failures are reported but do not stop the
# teardown, so a half-built setup can still be cleaned up (a missing resource is not an error).
FAILED=0
step() {
  local desc="$1"; shift
  if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "[dry-run] $desc"; echo "          $*"; return 0
  fi
  echo "- $desc"
  if ! out="$("$@" 2>&1)"; then
    if grep -qiE "not.found|does not exist|NOT_FOUND|was not found" <<<"$out"; then
      echo "    already gone"
    else
      echo "    FAILED: $out" >&2; FAILED=1
    fi
  fi
}

echo "Project : $PROJECT_ID ($REGION)"
echo "Deletes : Cloud Run service $SERVICE, Artifact Registry repo $AR_REPO, service accounts,"
echo "          workload identity pool $POOL_ID$([[ $DELETE_BUDGET -eq 1 ]] && echo ', budget')"

if [[ "$ASSUME_YES" -ne 1 && "$DRY_RUN" -ne 1 ]]; then
  [[ -t 0 ]] || { echo "Not a terminal: pass --yes to confirm non-interactively." >&2; exit 1; }
  read -r -p "Type the project ID to confirm: " ANSWER
  [[ "$ANSWER" == "$PROJECT_ID" ]] || { echo "Did not match. Aborting." >&2; exit 1; }
fi
echo

step "Delete Cloud Run service" \
  gcloud run services delete "$SERVICE" --project "$PROJECT_ID" --region "$REGION" --quiet
step "Delete Artifact Registry repository (and every image in it)" \
  gcloud artifacts repositories delete "$AR_REPO" --project "$PROJECT_ID" --location "$REGION" --quiet
step "Remove deploy account's project role" \
  gcloud projects remove-iam-policy-binding "$PROJECT_ID" \
    --member "serviceAccount:${DEPLOY_SA}" --role roles/run.developer --condition=None --quiet
step "Delete workload identity provider" \
  gcloud iam workload-identity-pools providers delete "$PROVIDER_ID" \
    --project "$PROJECT_ID" --location global --workload-identity-pool "$POOL_ID" --quiet
step "Delete workload identity pool (its ID stays reserved ~30 days)" \
  gcloud iam workload-identity-pools delete "$POOL_ID" --project "$PROJECT_ID" --location global --quiet
step "Delete deploy service account" \
  gcloud iam service-accounts delete "$DEPLOY_SA" --project "$PROJECT_ID" --quiet
step "Delete runtime service account" \
  gcloud iam service-accounts delete "$RUNTIME_SA" --project "$PROJECT_ID" --quiet

if [[ "$DELETE_BUDGET" -eq 1 ]]; then
  if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "[dry-run] Delete budget free-tier-guard-${PROJECT_ID} (looked up by display name)"
  else
    ACCOUNT="$(gcloud billing projects describe "$PROJECT_ID" --format='value(billingAccountName)' 2>/dev/null | sed 's#billingAccounts/##' || true)"
    BUDGET="$(gcloud billing budgets list --billing-account="$ACCOUNT" \
      --filter="displayName=free-tier-guard-${PROJECT_ID}" --format='value(name)' 2>/dev/null || true)"
    if [[ -n "$BUDGET" ]]; then
      step "Delete budget" gcloud billing budgets delete "$BUDGET"
    else
      echo "- budget not found (or billing not readable): skipped"
    fi
  fi
fi

echo
if [[ "$DRY_RUN" -eq 1 ]]; then
  echo "Dry run finished. Nothing was changed."; exit 0
fi

echo "Verification (each list should be empty):"
gcloud run services list --project "$PROJECT_ID" --region "$REGION" --format='value(metadata.name)' 2>&1 | sed 's/^/  run services: /' || true
gcloud artifacts repositories list --project "$PROJECT_ID" --location "$REGION" --format='value(name)' 2>&1 | sed 's/^/  registries  : /' || true
gcloud compute addresses list --project "$PROJECT_ID" --format='value(name)' 2>&1 | sed 's/^/  static IPs  : /' || true

if [[ "$FAILED" -ne 0 ]]; then
  echo "Teardown finished WITH FAILURES above." >&2; exit 1
fi
echo "Teardown complete. Check Billing > Reports tomorrow to confirm nothing is still accruing."
