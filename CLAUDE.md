# Claude repository instructions

Treat the GCP VM architecture in `PROJECT_SPEC.md` as the only source of truth.

- VM: `lab-vm`, GCE `e2-micro`, `us-central1-a`.
- Docker services: Grafana, Prometheus, `demo-app`, and `loadgen`.
- Persistence: `/var/lib/lab/grafana-data` (Grafana) and `/var/lib/lab/prometheus-data` (Prometheus, 24h retention).
- Access: IAP TCP forwarding (`localhost:3000`).
- Credential: `lab-grafana-admin-password` in GCP Secret Manager.
- Deployment path: `deploy/gcp-vm/`.

INC-A uses `FAULT_MODE=memory_leak` (sawtooth RSS growth, OOM restarts at 128 MiB).
INC-B uses `FAULT_MODE=errors_latency` (about 40% `5xx` (32-47%), p95 about 2.2s, flat memory).

Do not introduce any other cloud, orchestrator, serverless platform or provisioning tool, real secrets, or concrete project IDs/numbers (use `<PROJECT_ID>`, `<PROJECT_NUMBER>`). Run `scripts/check-repo.sh` before finishing.
