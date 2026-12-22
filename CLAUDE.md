# Claude repository instructions

Treat the GCP VM architecture in `PROJECT_SPEC.md` as the only source of truth.

- VM: `lab-vm`, GCE `e2-micro`, `us-central1-a`.
- Docker services: Grafana, Prometheus, `demo-app`, and `loadgen`.
- Persistence: `/var/lib/lab/grafana-data` (Grafana) and `/var/lib/lab/prometheus-data` (Prometheus, 24h retention).
- Access: IAP TCP forwarding (`127.0.0.1:3000`).
- Credential: `lab-grafana-admin-password` in GCP Secret Manager.
- Deployment path: `deploy/gcp-vm/`.

INC-A uses `FAULT_MODE=memory_leak` (sawtooth RSS growth, OOM restarts at 128 MiB).
INC-B uses `FAULT_MODE=errors_latency` (~36% `5xx`, ~2.5s p95 latency, flat memory).

Do not introduce AWS, Kubernetes, Cloud Run, Terraform, real secrets, or concrete project IDs/numbers (`<PROJECT_ID>`, `<PROJECT_NUMBER>`).
