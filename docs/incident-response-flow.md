# Incident Response Flow (Auto-Triage, Approve-to-Fix)

Target architecture: single GCP `e2-micro` VM (`lab-vm`, `us-central1-a`, 1 GB RAM) running Docker containers (`grafana`, `prometheus`, `demo-app`, `loadgen`) with IAP-only access and `<PROJECT_ID>` / `<PROJECT_NUMBER>` placeholders.

## Incidents Covered

- **INC-A (`memory_leak`):** Container memory approaching the 128 MiB ceiling or container restarts/OOM signals.
- **INC-B (`errors_latency`):** Elevated HTTP `5xx` ratio or `p95` latency degradation.

## Workflow Stages

1. **Detect:** Grafana OSS 13.3.0 evaluates provisioned alert rules under `deploy/gcp-vm/grafana/provisioning/alerting/`.
2. **Auto-Triage (`auto-triage` job):** Connects to `lab-vm` over IAP SSH (`--tunnel-through-iap`) and runs `deploy/gcp-vm/remediate.sh --incident <A|B> --triage-only`, uploading a triage artifact.
3. **Approve-to-Fix (`approved-remediation` job):** Gated behind the `lab-vm-production` GitHub Actions environment approval rule before mutating state.
4. **Remediate & Verify:** Runs `deploy/gcp-vm/remediate.sh --incident <A|B> --yes` (which resets `demo-app` via `deploy/gcp-vm/vm-incident.sh none`), polls `/health` for HTTP `200`, and checks Prometheus target health (`up == 1`).

## Local Verification Commands

- Dry-run: `deploy/gcp-vm/remediate.sh --incident A --dry-run`
- Audit: `scripts/check-repo.sh`
