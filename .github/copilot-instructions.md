# Repository instructions

This repository implements one and only one verified architecture.

## Required architecture

- GCP Compute Engine VM `lab-vm` (`e2-micro`, `us-central1-a`).
- Docker containers for Grafana OSS 13.3.0, Prometheus, `demo-app`, and `loadgen`.
- Grafana persistence at `/var/lib/lab/grafana-data`; Prometheus data at `/var/lib/lab/prometheus-data` (24h retention).
- Access strictly via IAP TCP forwarding to `127.0.0.1:3000`.
- Admin password in GCP Secret Manager secret `lab-grafana-admin-password`.
- `deploy/gcp-vm/` is the only deployment and incident automation path.

## Incident facts

- INC-A: `FAULT_MODE=memory_leak`, sawtooth RSS growth, OOM restarts at the 128 MiB limit.
- INC-B: `FAULT_MODE=errors_latency`, approximately 36% `5xx`, approximately 2.5s p95 latency, flat memory.

Use `deploy/gcp-vm/vm-incident.sh A`, `B`, or `none` for incident control and recovery.

## Prohibitions and secrets

- Do not introduce AWS, EKS, Kubernetes, Cloud Run, Terraform infrastructure, or alternate architectures.
- Never commit passwords, tokens, keys, project IDs, or project numbers; use `<PROJECT_ID>` and `<PROJECT_NUMBER>`.

## Validation

- Run `bash -n` on shell scripts and validate JSON/YAML/Markdown links.
- Never claim live VM behavior from static checks alone.
