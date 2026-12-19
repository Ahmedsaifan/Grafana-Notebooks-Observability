#!/usr/bin/env bash
set -euo pipefail

PROJECT_ID="${PROJECT_ID:?PROJECT_ID is required}"
REGION="${REGION:-us-central1}"
REPOSITORY="${ARTIFACT_REGISTRY_REPOSITORY:-grafana-notebooks}"
POOL="${WIF_POOL:-github-actions}"
PROVIDER="${WIF_PROVIDER:-github-actions}"
SERVICE_ACCOUNT="${WIF_SERVICE_ACCOUNT:-github-actions}"
SECRET_NAME="${GRAFANA_ADMIN_SECRET:-grafana-admin-password}"

SERVICES=(grafana-notebooks-prometheus grafana-notebooks grafana-demo)

for service in "${SERVICES[@]}"; do
  gcloud run services delete "$service" --project="$PROJECT_ID" --region="$REGION" --quiet 2>/dev/null || true
done

gcloud secrets delete "$SECRET_NAME" --project="$PROJECT_ID" --quiet 2>/dev/null || true
gcloud iam service-accounts delete "${SERVICE_ACCOUNT}@${PROJECT_ID}.iam.gserviceaccount.com" \
  --project="$PROJECT_ID" --quiet 2>/dev/null || true
gcloud iam workload-identity-pools providers delete "$PROVIDER" \
  --project="$PROJECT_ID" --location="global" --workload-identity-pool="$POOL" --quiet 2>/dev/null || true
gcloud iam workload-identity-pools delete "$POOL" \
  --project="$PROJECT_ID" --location="global" --quiet 2>/dev/null || true
gcloud artifacts repositories delete "$REPOSITORY" \
  --project="$PROJECT_ID" --location="$REGION" --quiet 2>/dev/null || true

echo "Deleted Cloud Run services and GCP CI identities for project ${PROJECT_ID}."
