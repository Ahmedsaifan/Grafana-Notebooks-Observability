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
export WIF_POOL="github-actions"
export WIF_PROVIDER="github-actions"
export WIF_SERVICE_ACCOUNT="github-actions"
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

```bash
gcloud artifacts repositories create "$REPOSITORY" \
  --repository-format=docker \
  --location="$REGION" \
  --project="$PROJECT_ID" \
  --description="Grafana Notebooks stack images"
```

Delete old local-image digests and keep only the current Cloud Run revision; the repository must remain below 0.5 GB.

## 3. Create the Grafana admin secret

Never place the password in a workflow or repository. Store it in Secret Manager:

```bash
printf '%s' "$GRAFANA_ADMIN_PASSWORD" |
  gcloud secrets create grafana-admin-password \
    --project="$PROJECT_ID" \
    --replication-policy="automatic" \
    --data-file=-
```

The Cloud Run runtime secret is bound by the deployment workflow.

## 4. Create the workload identity pool and provider

```bash
gcloud iam workload-identity-pools create "$WIF_POOL" \
  --project="$PROJECT_ID" \
  --location="global" \
  --display-name="GitHub Actions"

gcloud iam workload-identity-pools providers create-oidc "$WIF_PROVIDER" \
  --project="$PROJECT_ID" \
  --location="global" \
  --workload-identity-pool="$WIF_POOL" \
  --display-name="GitHub Actions OIDC" \
  --issuer-uri="https://token.actions.githubusercontent.com" \
  --attribute-mapping="google.subject=assertion.sub,attribute.actor=assertion.actor,attribute.repository=assertion.repository,attribute.repository_owner=assertion.repository_owner,attribute.ref=assertion.ref" \
  --attribute-condition="attribute.repository=='${GITHUB_OWNER}/${GITHUB_REPOSITORY}'"
```

Create the deployer service account:

```bash
gcloud iam service-accounts create "$WIF_SERVICE_ACCOUNT" \
  --project="$PROJECT_ID" \
  --display-name="GitHub Actions Cloud Run deployer"

export WIF_PRINCIPAL="principalSet://iam.googleapis.com/projects/$(gcloud projects describe "$PROJECT_ID" --format='value(projectNumber)')/locations/global/workloadIdentityPools/${WIF_POOL}/attribute.repository/${GITHUB_OWNER}/${GITHUB_REPOSITORY}"

gcloud iam service-accounts add-iam-policy-binding \
  "${WIF_SERVICE_ACCOUNT}@${PROJECT_ID}.iam.gserviceaccount.com" \
  --project="$PROJECT_ID" \
  --role="roles/iam.workloadIdentityUser" \
  --member="$WIF_PRINCIPAL"
```

Grant only deployment responsibilities:

```bash
for ROLE in \
  roles/run.admin \
  roles/artifactregistry.writer \
  roles/iam.serviceAccountUser \
  roles/secretmanager.secretAccessor
do
  gcloud projects add-iam-policy-binding "$PROJECT_ID" \
    --member="serviceAccount:${WIF_SERVICE_ACCOUNT}@${PROJECT_ID}.iam.gserviceaccount.com" \
    --role="$ROLE"
done
```

Get the provider resource name for the GitHub repository variables:

```bash
gcloud iam workload-identity-pools providers describe "$WIF_PROVIDER" \
  --project="$PROJECT_ID" \
  --location="global" \
  --workload-identity-pool="$WIF_POOL" \
  --format="value(name)"
```

## 5. Configure GitHub Actions variables

In **GitHub > Settings > Secrets and variables > Actions > Variables**, set:

| Variable | Value |
|---|---|
| `WIF_PROVIDER` | output of the provider describe command |
| `WIF_SERVICE_ACCOUNT` | `${WIF_SERVICE_ACCOUNT}@${PROJECT_ID}.iam.gserviceaccount.com` |

The deployment workflow already targets `psychic-expanse-250307`; no project-ID variable or JSON service-account key is required.

## 6. Verify the existing billing budget

The RM50 monthly budget alert is already configured for `AHMEDSAIFAN@GMAIL.COM`. Do not create another budget. To confirm the billing account's existing budget:

```bash
gcloud billing budgets list --billing-account="$BILLING_ACCOUNT_ID"
```

## 7. Deploy

Push to `main` or manually run **Deploy Grafana stack to Cloud Run**. The workflow deploys:

- `grafana-demo` at scale 0-1
- `grafana-notebooks-prometheus` at scale 0-1
- `grafana-notebooks` at scale 0-1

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
