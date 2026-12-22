# GCP setup for Grafana Notebooks

This setup configures the existing GCP project `psychic-expanse-250307`, GitHub Workload Identity Federation, Artifact Registry, and the Grafana admin secret. Billing is already linked, and the RM50 monthly budget alert for `AHMEDSAIFAN@GMAIL.COM` is already created; this guide does not create or modify a budget. No Cloud SQL, NAT gateway, or external HTTP(S) load balancer is created.

Set these shell variables once:

```bash
export PROJECT_ID="psychic-expanse-250307"
export REGION="us-central1"
export BILLING_ACCOUNT_ID="01191F-33D212-BFFAF4"
export GITHUB_OWNER="Ahmedsaifan"
export GITHUB_REPOSITORY="Grafana-Notebooks-Observability"
export ALERT_EMAIL="AHMEDSAIFAN@GMAIL.COM"
export WIF_POOL="github-pool"
export WIF_PROVIDER="github-provider"
export WIF_SERVICE_ACCOUNT="github-actions-deployer"
export REPOSITORY="grafana-notebooks"
read -rsp "Grafana admin password: " GRAFANA_ADMIN_PASSWORD
echo
export GRAFANA_ADMIN_PASSWORD
```

## 1. Create and configure the project

The project already exists and its billing account is already linked. Confirm the active account and project before continuing:

```bash
gcloud config set project "$PROJECT_ID"
gcloud projects describe "$PROJECT_ID" --format="value(projectId)"
gcloud billing projects describe "$PROJECT_ID"

gcloud services enable \
  run.googleapis.com \
  artifactregistry.googleapis.com \
  iam.googleapis.com \
  iamcredentials.googleapis.com \
  sts.googleapis.com \
  secretmanager.googleapis.com \
  cloudresourcemanager.googleapis.com \
  billingbudgets.googleapis.com \
  monitoring.googleapis.com
```

Choose an organization policy or service boundary appropriate for your account before deployment.

## 2. Create Artifact Registry

Check first; only create the repository if it does not already exist. The deployment workflow expects it to be present and pushes images to it using `roles/artifactregistry.writer`.

```bash
if ! gcloud artifacts repositories describe "$REPOSITORY" \
  --location="$REGION" --project="$PROJECT_ID" >/dev/null 2>&1; then
  gcloud artifacts repositories create "$REPOSITORY" \
    --repository-format=docker \
    --location="$REGION" \
    --project="$PROJECT_ID" \
    --description="Grafana Notebooks stack images"
fi
```

Delete old local-image digests and keep only the current Cloud Run revision; the repository must remain below 0.5 GB.

## 3. Create the Grafana admin secret

Never place the password in a workflow or repository. Store it in Secret Manager:

```bash
if ! gcloud secrets describe grafana-admin-password --project="$PROJECT_ID" >/dev/null 2>&1; then
  printf '%s' "$GRAFANA_ADMIN_PASSWORD" |
    gcloud secrets create grafana-admin-password \
      --project="$PROJECT_ID" \
      --replication-policy="automatic" \
      --data-file=-
fi
```

The Cloud Run runtime secret is bound by the deployment workflow.

## 4. Verify Workload Identity Federation

The GitHub repository variables have been set to the provider and service account names shown below. Confirm these GCP resources exist and inspect the provider condition before deploying:

```bash
gcloud iam workload-identity-pools describe "$WIF_POOL" \
  --project="$PROJECT_ID" \
  --location="global"

gcloud iam workload-identity-pools providers describe "$WIF_PROVIDER" \
  --project="$PROJECT_ID" \
  --location="global" \
  --workload-identity-pool="$WIF_POOL" \
  --format="yaml"

gcloud iam service-accounts describe \
  "${WIF_SERVICE_ACCOUNT}@${PROJECT_ID}.iam.gserviceaccount.com" \
  --project="$PROJECT_ID" \
  --format="yaml"
```

The provider must trust only this repository (`Ahmedsaifan/Grafana-Notebooks-Observability`). If any resource is missing, create only that resource; do not rerun create commands against existing resources. For reference, the provider resource name is:

```text
projects/740455433616/locations/global/workloadIdentityPools/github-pool/providers/github-provider
```

Create any missing resources with the repository-restricted provider condition below. Each resource is created only when its `describe` command fails:

```bash
if ! gcloud iam workload-identity-pools describe "$WIF_POOL" \
  --project="$PROJECT_ID" --location="global" >/dev/null 2>&1; then
  gcloud iam workload-identity-pools create "$WIF_POOL" \
    --project="$PROJECT_ID" \
    --location="global" \
    --display-name="GitHub Actions"
fi

if ! gcloud iam workload-identity-pools providers describe "$WIF_PROVIDER" \
  --project="$PROJECT_ID" --location="global" \
  --workload-identity-pool="$WIF_POOL" >/dev/null 2>&1; then
  gcloud iam workload-identity-pools providers create-oidc "$WIF_PROVIDER" \
    --project="$PROJECT_ID" \
    --location="global" \
    --workload-identity-pool="$WIF_POOL" \
    --display-name="GitHub Actions OIDC" \
    --issuer-uri="https://token.actions.githubusercontent.com" \
    --attribute-mapping="google.subject=assertion.sub,attribute.actor=assertion.actor,attribute.repository=assertion.repository,attribute.repository_owner=assertion.repository_owner,attribute.ref=assertion.ref" \
    --attribute-condition="attribute.repository=='${GITHUB_OWNER}/${GITHUB_REPOSITORY}'"
fi

if ! gcloud iam service-accounts describe \
  "${WIF_SERVICE_ACCOUNT}@${PROJECT_ID}.iam.gserviceaccount.com" \
  --project="$PROJECT_ID" >/dev/null 2>&1; then
  gcloud iam service-accounts create "$WIF_SERVICE_ACCOUNT" \
    --project="$PROJECT_ID" \
    --display-name="GitHub Actions Cloud Run deployer"
fi
```

If the provider exists but lacks the repository restriction, update its condition before using it.

The workload identity principal binding and deployer roles must also be present. These commands are safe to rerun:

```bash
export WIF_PRINCIPAL="principalSet://iam.googleapis.com/projects/740455433616/locations/global/workloadIdentityPools/${WIF_POOL}/attribute.repository/${GITHUB_OWNER}/${GITHUB_REPOSITORY}"

gcloud iam service-accounts add-iam-policy-binding \
  "${WIF_SERVICE_ACCOUNT}@${PROJECT_ID}.iam.gserviceaccount.com" \
  --project="$PROJECT_ID" \
  --role="roles/iam.workloadIdentityUser" \
  --member="$WIF_PRINCIPAL"

for ROLE in \
  roles/run.admin \
  roles/artifactregistry.writer \
  roles/iam.serviceAccountUser
do
  gcloud projects add-iam-policy-binding "$PROJECT_ID" \
    --member="serviceAccount:${WIF_SERVICE_ACCOUNT}@${PROJECT_ID}.iam.gserviceaccount.com" \
    --role="$ROLE"
done
```

Grant the Cloud Run runtime identity access to only the Grafana password secret:

```bash
gcloud secrets add-iam-policy-binding grafana-admin-password \
  --project="$PROJECT_ID" \
  --member="serviceAccount:${WIF_SERVICE_ACCOUNT}@${PROJECT_ID}.iam.gserviceaccount.com" \
  --role="roles/secretmanager.secretAccessor"
```

## 5. Configure GitHub Actions variables

The repository-level GitHub Actions variables are now set. Verify they match:

| Variable | Value |
|---|---|
| `WIF_PROVIDER` | `projects/740455433616/locations/global/workloadIdentityPools/github-pool/providers/github-provider` |
| `WIF_SERVICE_ACCOUNT` | `github-actions-deployer@psychic-expanse-250307.iam.gserviceaccount.com` |

No project-ID variable or JSON service-account key is required. The workflow targets `psychic-expanse-250307`.

## 6. Verify the existing billing budget

The RM50 monthly budget alert is already configured for `AHMEDSAIFAN@GMAIL.COM`. Do not create another budget. To confirm the billing account's existing budget:

```bash
gcloud billing budgets list --billing-account="$BILLING_ACCOUNT_ID"
```

## 7. Deploy

After all verification above, merge the deployment PR to `main` or manually run **Deploy Grafana stack to Cloud Run** from the `main` branch. The workflow deploys:

- `grafana-demo` at scale 0-1
- `grafana-notebooks-prometheus` at scale 0-1
- `grafana-notebooks` at scale 0-1 (single instance to keep its ephemeral SQLite session store consistent)

The workflow also sets Grafana's `GF_SERVER_ROOT_URL` to its HTTPS Cloud Run service URL so redirects and browser sessions use the external URL correctly.
It also imports `docs/notebooks/payment-api-latency-incident.json` through Grafana's v2beta1 Notebooks API, sends live baseline/incident/recovery requests to the demo app, and verifies the resulting observed counters in Prometheus before the workflow succeeds. The deployer identity must be able to read `grafana-admin-password` from Secret Manager for seeding; grant `roles/secretmanager.secretAccessor` to `github-actions-deployer@psychic-expanse-250307.iam.gserviceaccount.com` on that secret. The incident is an intentionally induced demo exercise, not customer or production telemetry. Take screenshots/export edits before teardown; Cloud Run's Grafana and Prometheus filesystems are ephemeral.

Retrieve the Grafana URL:

```bash
gcloud run services describe grafana-notebooks \
  --project="$PROJECT_ID" \
  --region="$REGION" \
  --format="value(status.url)"
```

The generated Grafana admin password comes only from Secret Manager. Sign in with user `admin`.

## 8. Free-tier cost controls

- Cloud Run minimum instances are `0`.
- Prometheus retention is 6 hours.
- Artifact Registry is restricted to the `grafana-notebooks` repository.
- Delete unused images and revisions regularly.
- The workflow never creates Cloud SQL, NAT Gateway, or external HTTP(S) Load Balancer resources.
- Run `PROJECT_ID="$PROJECT_ID" ./scripts/teardown_gcp.sh` to delete the deployed services and CI identities.
