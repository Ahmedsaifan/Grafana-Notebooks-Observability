# CLAUDE.md

## Project Context
- Repository: `Ahmedsaifan/Grafana-Notebooks-Observability`
- Reference architecture: `PROJECT_SPEC.md` (Grafana OSS 13.3.0 + Prometheus incident -> Notebook -> postmortem workflow).
- Current deployment reality: GCP project `psychic-expanse-250307` (`us-central1`) uses Workload Identity Federation (`github-pool` / `github-provider`, `github-actions-deployer@psychic-expanse-250307.iam.gserviceaccount.com`), Artifact Registry (`grafana-notebooks`), and Secret Manager (`grafana-admin-password`).
- Guardrails: Keep Cloud Run at `min-instances=0` for repo workflows; use a temporary `e2-micro` VM only when continuous scraping, durable TSDB/session state, or real incident screenshots are required, then destroy it.

## Non-Negotiable Constraints
- Never commit credentials, service-account JSON keys, or raw Grafana admin passwords.
- Do not create NAT Gateways, external HTTP(S) load balancers, or duplicate billing budgets.
- Keep Artifact Registry under 0.5 GB by retaining cleanup policies and pruning old digests.
- Treat Grafana Notebooks as preview (`dashboard.notebooks`, `v2beta1` API constraints); export notebooks/postmortems to Git so they survive teardown.

## Key Paths
- `manifests/` - Kustomize/Kubernetes manifests and policies
- `demo-app/` - Instrumented app with latency, error, and saturation failure modes
- `scripts/` - Provisioning, export, helper, and teardown scripts
- `docs/notebooks/` and `docs/postmortems/` - Exported notebooks, templates, and incident records
- `.github/workflows/` - CI lint, scan, deploy, and teardown workflows

## Common Verification Commands
- Cloud Run inventory: `gcloud run services list --project=psychic-expanse-250307 --region=us-central1`
- Scale-to-zero check: `gcloud run services describe grafana-notebooks --project=psychic-expanse-250307 --region=us-central1 --format='value(spec.template.metadata.annotations."autoscaling.knative.dev/minScale")'`
- Artifact Registry check: `gcloud artifacts docker images list us-central1-docker.pkg.dev/psychic-expanse-250307/grafana-notebooks --include-tags`
- VM cleanup (after screenshots): `gcloud compute instances delete grafana-lab-vm --zone=us-central1-a --project=psychic-expanse-250307 --quiet`
