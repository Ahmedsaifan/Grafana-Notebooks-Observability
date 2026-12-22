# Deploy to GCP Cloud Run on the Always Free tier

GitHub Actions builds the `demo-app` image and deploys it to **Cloud Run** in `us-central1`, authenticating with **Workload Identity Federation** (no service-account keys). Everything is sized to stay inside the Always Free allowances; every step that could cost money is called out.

| | |
|---|---|
| GitHub repo | `Ahmedsaifan/evidence-first-sre-lab`, branch `main` |
| GCP project | `psychic-expanse-250307` |
| Region | `us-central1` (Always Free eligible; also `us-east1`, `us-west1`) |
| Compute | Cloud Run, scale to zero (`min-instances=0`, `max-instances=2`) |
| Registry | Artifact Registry (Docker), same region, cleanup policy |
| Not used | Cloud SQL, NAT gateways, load balancers, VPC connectors, static IPs, Cloud Build |

## What runs on Cloud Run, and what does not

Only **`demo-app`** (the incident-lab service) goes to Cloud Run. **Grafana and Prometheus stay on Kubernetes** (local k3d or an ephemeral EKS cluster, see the main README): they need a persistent disk and an always-on process, which conflicts with scale-to-zero and would not be free. On GCP you can still watch the service with Cloud Monitoring (included in the free tier): Cloud Run's *Metrics* tab shows request count by response class, request latency, memory utilisation and instance count, which is enough to see Scenarios A and B.

## Repo layout changes

```text
.github/workflows/deploy.yml        NEW   verify (PRs) + build, push and deploy (main)
.github/dependabot.yml              CHANGED  also watches the demo-app base image
demo-app/Dockerfile                 CHANGED  Cloud Run ready (PORT, exec form, non-root)
demo-app/.dockerignore              NEW   smaller build context
demo-app/app.py                     CHANGED  adds /health next to /healthz
deploy/gcp/ar-cleanup-policy.json   NEW   keeps Artifact Registry under the free storage
docs/gcp-free-tier-deploy.md        NEW   this guide
scripts/gcp-teardown.sh             NEW   removes everything this guide creates
```

### Health endpoint notes

- Cloud Run **reserves URL paths ending in `z`** (for example `/healthz`) at its frontend: a request from outside gets Google's 404 and never reaches the container. The docs' advice is to avoid such paths.
- The app therefore serves **`/health`** (used by the Cloud Run startup probe and by smoke tests) and still serves **`/healthz`** (used by the Kubernetes probes, which are unaffected).
- Neither is counted in the request metrics, and neither does work, so probes stay cheap.
- Cloud Run sets `PORT` (8080); the app reads it and listens on `0.0.0.0`.
- The startup probe (`/health`, every 5 s, 6 tries) decides whether a revision receives traffic. No liveness probe is configured on purpose: it adds billed time to an instance that may be idle.

## How much traffic is free

Request-based billing (the default, and what the workflow configures) has a free tier of **2 million requests, 180,000 vCPU-seconds and 360,000 GiB-seconds per month**, aggregated per **billing account**, plus **1 GiB** of outbound transfer within North America.

| Limit | Budget with 1 vCPU / 256 MiB | Reading |
|---|---|---|
| CPU 180,000 vCPU-s | about 50 hours of billed instance time a month | **the limit you will hit first** |
| Memory 360,000 GiB-s | about 400 hours at 0.25 GiB | not binding |
| Requests 2,000,000 | about 66,000 a day | not binding for a demo |

An instance is billed from the start of its first request to the end of its last (plus startup and shutdown), and concurrent requests share one instance (`--concurrency 80`), so a demo with a few hundred requests a day uses a tiny fraction. Fault scenario B (about 0.8 s per request) and A (OOM restarts) consume more billed time, so run them briefly.

## Prerequisites

- `gcloud` (authenticated as an owner of the project), `gh` (authenticated, optional), and `git`.
- **Git Bash on Windows:** run `export MSYS_NO_PATHCONV=1` first so Git Bash does not rewrite resource paths. The commands below otherwise work unchanged.
- Your billing account is linked to `psychic-expanse-250307`. Check it:

```bash
gcloud billing projects describe psychic-expanse-250307
```

## Step-by-step setup

### 0. Variables

```bash
export MSYS_NO_PATHCONV=1                     # Git Bash on Windows only; harmless elsewhere

export PROJECT_ID="psychic-expanse-250307"
export REGION="us-central1"
export GH_OWNER="Ahmedsaifan"                 # case-sensitive: copy exactly from the repo URL
export GH_REPO="evidence-first-sre-lab"
export AR_REPO="evidence-lab"
export SERVICE="evidence-lab-demo"
export RUNTIME_SA_NAME="evidence-lab-run"
export DEPLOY_SA_NAME="evidence-lab-deploy"
export POOL_ID="gh-actions"
export PROVIDER_ID="github-oidc"

gcloud config set project "$PROJECT_ID"
export PROJECT_NUMBER="$(gcloud projects describe "$PROJECT_ID" --format='value(projectNumber)')"
export RUNTIME_SA="${RUNTIME_SA_NAME}@${PROJECT_ID}.iam.gserviceaccount.com"
export DEPLOY_SA="${DEPLOY_SA_NAME}@${PROJECT_ID}.iam.gserviceaccount.com"
```

### 1. Enable only the APIs needed

```bash
gcloud services enable \
  run.googleapis.com artifactregistry.googleapis.com \
  iam.googleapis.com iamcredentials.googleapis.com sts.googleapis.com \
  cloudresourcemanager.googleapis.com billingbudgets.googleapis.com
```

Deliberately **not** enabled: Cloud Build (`cloudbuild.googleapis.com`), Container Scanning (`containerscanning.googleapis.com`), Compute, VPC Access, Cloud SQL.

### 2. Artifact Registry repository with automatic cleanup

```bash
gcloud artifacts repositories create "$AR_REPO" \
  --repository-format=docker --location="$REGION" \
  --description="evidence-first-sre-lab images" \
  --disable-vulnerability-scanning        # automatic scanning is billed per image

gcloud artifacts repositories set-cleanup-policies "$AR_REPO" \
  --location="$REGION" --policy=deploy/gcp/ar-cleanup-policy.json

# Confirm the policy is live (cleanupPolicyDryRun must be false)
gcloud artifacts repositories describe "$AR_REPO" --location="$REGION" \
  --format='yaml(cleanupPolicies,cleanupPolicyDryRun)'
```

The policy keeps the 3 newest versions (so the live image is never deleted), and deletes untagged images and anything older than 7 days. The image is tiny, but the free allowance is only 0.5 GiB for the whole billing account, so old versions should not pile up.

### 3. Two service accounts

```bash
# Runtime identity of the container: gets NO roles. (The default compute account has Editor.)
gcloud iam service-accounts create "$RUNTIME_SA_NAME" \
  --display-name="Evidence lab Cloud Run runtime (no roles)"

# Identity GitHub Actions impersonates to deploy
gcloud iam service-accounts create "$DEPLOY_SA_NAME" \
  --display-name="Evidence lab GitHub Actions deployer"

sleep 15   # let IAM propagate before binding roles
```

### 4. Least-privilege IAM

```bash
# Create and update Cloud Run services (cannot change who may invoke them)
gcloud projects add-iam-policy-binding "$PROJECT_ID" \
  --member="serviceAccount:${DEPLOY_SA}" --role="roles/run.developer" --condition=None

# Push images to this one repository only
gcloud artifacts repositories add-iam-policy-binding "$AR_REPO" --location="$REGION" \
  --member="serviceAccount:${DEPLOY_SA}" --role="roles/artifactregistry.writer"

# Allowed to run services AS the runtime account, and only that account
gcloud iam service-accounts add-iam-policy-binding "$RUNTIME_SA" \
  --member="serviceAccount:${DEPLOY_SA}" --role="roles/iam.serviceAccountUser"
```

| Principal | Role | Scope |
|---|---|---|
| Deploy SA | `roles/run.developer` | project (needed to create the first service) |
| Deploy SA | `roles/artifactregistry.writer` | the one repository |
| Deploy SA | `roles/iam.serviceAccountUser` | the runtime SA only |
| Runtime SA | none | n/a |

The deploy account cannot grant public access, create keys, touch billing, or act as any other account.

### 5. Workload Identity Federation (keyless auth)

```bash
gcloud iam workload-identity-pools create "$POOL_ID" \
  --location=global --display-name="GitHub Actions"

gcloud iam workload-identity-pools providers create-oidc "$PROVIDER_ID" \
  --location=global --workload-identity-pool="$POOL_ID" \
  --display-name="GitHub OIDC" \
  --issuer-uri="https://token.actions.githubusercontent.com" \
  --attribute-mapping="google.subject=assertion.sub,attribute.repository=assertion.repository,attribute.repository_owner=assertion.repository_owner,attribute.ref=assertion.ref" \
  --attribute-condition="assertion.repository=='${GH_OWNER}/${GH_REPO}' && assertion.ref=='refs/heads/main'"

# Only identities from THIS repo may impersonate the deploy account
gcloud iam service-accounts add-iam-policy-binding "$DEPLOY_SA" \
  --role="roles/iam.workloadIdentityUser" \
  --member="principalSet://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${POOL_ID}/attribute.repository/${GH_OWNER}/${GH_REPO}"

export WIF_PROVIDER="$(gcloud iam workload-identity-pools providers describe "$PROVIDER_ID" \
  --location=global --workload-identity-pool="$POOL_ID" --format='value(name)')"
echo "$WIF_PROVIDER"
```

Two independent locks protect the deploy account: the provider only accepts tokens from this repository **and** the `main` branch, and the IAM binding only trusts this repository. Pull requests and forks cannot authenticate. If you rename the repository or the GitHub account, update both.

### 6. Give the repository its configuration (no secrets in Git)

None of these values is a credential, so they are repository **variables**. Set them in the UI (Settings, Secrets and variables, Actions, Variables) or with `gh`:

```bash
gh variable set GCP_PROJECT_ID   --repo "$GH_OWNER/$GH_REPO" --body "$PROJECT_ID"
gh variable set GCP_WIF_PROVIDER --repo "$GH_OWNER/$GH_REPO" --body "$WIF_PROVIDER"
gh variable set GCP_DEPLOY_SA    --repo "$GH_OWNER/$GH_REPO" --body "$DEPLOY_SA"
gh variable set GCP_RUNTIME_SA   --repo "$GH_OWNER/$GH_REPO" --body "$RUNTIME_SA"
gh variable set GCP_REGION       --repo "$GH_OWNER/$GH_REPO" --body "$REGION"
```

The workflow refuses to run outside `us-central1`, `us-east1` and `us-west1`. If the app later needs a real secret, store it in **Secret Manager** and mount it with `--set-secrets` (the workflow has a commented example); never put it in a variable or in the repository. Secret Manager's free tier is 6 active secret versions.

### 7. Billing budget alert

A budget **sends emails; it does not stop spending.** It is still your early warning, so set it before the first deploy.

```bash
export BILLING_ACCOUNT_ID="$(gcloud billing projects describe "$PROJECT_ID" \
  --format='value(billingAccountName)' | sed 's#billingAccounts/##')"

# Only if the Budgets API complains about a missing quota project:
gcloud config set billing/quota_project "$PROJECT_ID"

gcloud billing budgets create \
  --billing-account="$BILLING_ACCOUNT_ID" \
  --display-name="free-tier-guard-${PROJECT_ID}" \
  --budget-amount=1USD --calendar-period=month \
  --filter-projects="projects/${PROJECT_ID}" \
  --threshold-rule=percent=0.10 \
  --threshold-rule=percent=0.50 \
  --threshold-rule=percent=0.90 \
  --threshold-rule=percent=1.00 \
  --threshold-rule=percent=1.00,basis=forecasted-spend
```

Alerts fire at $0.10, $0.50, $0.90 and $1.00 of actual spend, and when the forecast reaches $1. Emails go to Billing Account Administrators and Users by default (check the address in the console).

**If the account is on the Free Trial:** promotional credit absorbs charges, so the default budget measures cost *after* credits and stays at $0 until the credit is gone, which would hide a free-tier overrun. Measure usage beyond the free tier but before promo credit by adding two flags to the command above:

```bash
  --credit-types-treatment=include-specified-credits --filter-credit-types=FREE_TIER
```

I could not run this against your account. If the API rejects `FREE_TIER`, copy the exact name from Billing, Reports, group by *Credit type*. Also check Billing, Budgets & alerts, to confirm the budget exists and shows your email.

Emergency stop (not automatic): `gcloud billing projects unlink "$PROJECT_ID"` detaches billing and stops paid services. It also stops everything else in the project, so use it only if spend is running away.

### 8. First deploy

```bash
git push origin main                 # or: gh workflow run deploy-cloud-run --repo "$GH_OWNER/$GH_REPO"
gh run watch --repo "$GH_OWNER/$GH_REPO"
```

The service starts **private** (nobody can invoke it). The deploy job passes once the new revision is ready and its startup probe succeeded.

### 9. Test the private service

```bash
gcloud run services add-iam-policy-binding "$SERVICE" --region="$REGION" \
  --member="user:$(gcloud config get-value account)" --role="roles/run.invoker"

URL="$(gcloud run services describe "$SERVICE" --region="$REGION" --format='value(status.url)')"
curl -H "Authorization: Bearer $(gcloud auth print-identity-token)" "$URL/work"
curl -H "Authorization: Bearer $(gcloud auth print-identity-token)" "$URL/metrics"
# or tunnel it: gcloud run services proxy "$SERVICE" --region="$REGION"   (then http://localhost:8080)
```

Remember that `$URL/healthz` returns Google's 404 from outside; use `/health`.

### 10. Run the incident scenarios on Cloud Run (optional)

```bash
gh workflow run deploy-cloud-run --repo "$GH_OWNER/$GH_REPO" -f fault_mode=errors_latency   # Scenario B
gh workflow run deploy-cloud-run --repo "$GH_OWNER/$GH_REPO" -f fault_mode=memory_leak      # Scenario A
```

Generate a little traffic (the curl commands above), then watch the service's *Metrics* tab and its logs. The next push to `main` resets the fault to `none`. Keep fault runs short: they bill more instance time.

### 11. Make it public (optional)

Keeping it private is the safest default: a public URL can be called by anyone, which can burn the free tier. The cost is bounded by `--max-instances 2` and the first 2 million requests being free (then $0.40 per million), but you decide:

```bash
gcloud run services add-iam-policy-binding "$SERVICE" --region="$REGION" \
  --member="allUsers" --role="roles/run.invoker"
gh variable set PUBLIC_ACCESS --repo "$GH_OWNER/$GH_REPO" --body true   # enables the public smoke test
```

To make it private again, remove the binding with `gcloud run services remove-iam-policy-binding` and set `PUBLIC_ACCESS` back to `false`.

### 12. Teardown

```bash
./scripts/gcp-teardown.sh --dry-run     # see what it would do
./scripts/gcp-teardown.sh               # asks you to type the project ID
```

It deletes the service, the registry, the identities and the federation pool. The budget is kept unless you pass `--delete-budget`. A deleted workload identity pool keeps its ID reserved for about 30 days, so to set up again immediately use new `POOL_ID`/`PROVIDER_ID` values.

## If you run Grafana on Cloud Run anyway

This guide does not recommend it ([ADR 0003](adr/0003-cloud-run-hosts-only-demo-app.md)), but if you do, expect these problems:

- **Random logouts.** Grafana keeps sessions in its own database, which on Cloud Run is SQLite on a per-instance temporary disk. With more than one instance, a request that lands on a different instance finds no session and sends you to the login page. Use `--max-instances 1`.
- **State disappears.** When the instance restarts or scales to zero, its disk is wiped: sessions, users, dashboards and **notebooks**. Provision datasources and dashboards from files, and run `scripts/export-notebooks.sh` regularly.
- **`min-instances 1` is not the fix.** An idle minimum instance is billed, so it leaves the free tier, and it still loses its disk on restart.
- **To keep state and use several instances**, give Grafana an external Postgres (`GF_DATABASE_TYPE`, `GF_DATABASE_HOST`, `GF_DATABASE_NAME`, `GF_DATABASE_USER`, `GF_DATABASE_PASSWORD__FILE`, `GF_DATABASE_SSL_MODE=require`), with the password from Secret Manager.
- **Set `GF_SERVER_ROOT_URL`** to the service's `https://...run.app/` URL. The sample `grafana.ini` uses `http://localhost:3000`, which breaks redirects.
- **Admin password:** mount it from Secret Manager (`--set-secrets "/etc/grafana/secrets/admin-password=NAME:latest"` plus `GF_SECURITY_ADMIN_PASSWORD__FILE`), never as a plain environment variable: those are readable in the console by anyone with view access to the service.
- **Keep it private** (no `allUsers` invoker) and reach it with `gcloud run services proxy`, unless you accept a public login page.

## Billing traps to verify

Tick these once after the first deploy, and again before leaving the project idle.

- [ ] **Artifact Registry storage stays under 0.5 GiB.** `gcloud artifacts docker images list ${REGION}-docker.pkg.dev/${PROJECT_ID}/${AR_REPO} --include-tags` shows few versions; the cleanup policy is live (`cleanupPolicyDryRun: false`). The 0.5 GiB allowance is shared by the whole billing account.
- [ ] **No stray registries.** `gcloud artifacts repositories list` shows only `evidence-lab`. A repository named `cloud-run-source-deploy` appears if anyone ever runs `gcloud run deploy --source` or uses the console's "continuous deployment": it also enables Cloud Build. Delete it and keep Cloud Build off (`gcloud builds list` is empty).
- [ ] **Vulnerability scanning is off.** `gcloud services list --enabled | grep -i containerscanning` returns nothing. Scanning is billed per scanned image.
- [ ] **Cloud Run is scale-to-zero and request-billed.** Describe the service: `minScale` is 0 (or unset), `maxScale` is 2, CPU throttling is on. The workflow's guard step fails the job if these drift. An idle minimum instance is billed.
- [ ] **One free tier per billing account, not per project.** Other Cloud Run services or projects on the same billing account draw from the same 180,000 vCPU-seconds. Check Billing, Reports, filter by service Cloud Run.
- [ ] **Region is free-eligible.** The service is in `us-central1`. The free tier is applied as a discount at Tier 1 prices, so a Tier 2 region would not be fully covered.
- [ ] **Egress is tiny.** 1 GiB a month leaves North America free; beyond it is billed. The app returns a few bytes, but do not serve large files, and keep images in the same region as Cloud Run (same-region pulls are free, cross-region pulls are not).
- [ ] **No billed IPv4 or networking add-ons.** All of these must return empty: `gcloud compute addresses list` (reserved static IPs are billed, and in-use public IPv4 is billed on VMs and GKE), `gcloud compute forwarding-rules list` (load balancers), `gcloud compute routers list` (Cloud NAT), `gcloud compute networks vpc-access connectors list --region=${REGION}` (a Serverless VPC Access connector runs billed VMs). Cloud Run's default `run.app` URL needs none of them.
- [ ] **Logging within 50 GiB a month.** Default settings are fine. Do not turn on Data Access audit logs for all services, and do not leave a fault scenario running against a public URL.
- [ ] **Secret Manager within 6 active versions** (if you add secrets): destroy old versions.
- [ ] **The budget works.** It appears under Billing, Budgets & alerts, and the email address is yours. Remember it warns but does not stop spend; see the Free Trial variant in step 7.
- [ ] **Free Trial end date.** If the account is on a trial (about 90 days or until the credit is spent), it must be upgraded to a paid account to keep resources. Always Free allowances continue after upgrading, which is the model this design targets. Billing, Overview shows which state you are in.
- [ ] **GitHub Actions minutes.** Public repositories are free; for a private repository check your plan's included minutes. The workflows are short, but the deploy job runs on every change under `demo-app/`.
- [ ] **Nothing left behind after teardown.** Re-run the list commands above; also check Billing, Reports the next day.

## Sources

- [Cloud Run pricing](https://cloud.google.com/run/pricing/?authuser=2): free tier amounts, billing model, idle instance billing, 1 GiB free North America transfer
- [Artifact Registry pricing](https://cloud.google.com/artifact-registry/pricing?hl=fi): 0.5 GiB free storage, same-location transfer free
- [Known issues in Cloud Run](https://docs.cloud.google.com/run/docs/issues?hl=en): reserved paths ending in `z`
- [google-github-actions/auth](https://github.com/google-github-actions/auth): Workload Identity Federation usage, attribute condition guidance
- `gcloud` 570.0.0 built-in help: flag names used in this guide were checked there, but the commands were not run against your project
