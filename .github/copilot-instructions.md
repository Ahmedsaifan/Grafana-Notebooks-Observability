# Repository instructions

This repository implements one and only one verified architecture, defined in `PROJECT_SPEC.md`.

## Required architecture

- GCP Compute Engine VM `lab-vm` (`e2-micro`, `us-central1-a`).
- Docker containers for Grafana OSS 13.3.0, Prometheus, `demo-app`, and `loadgen`.
- Grafana persistence at `/var/lib/lab/grafana-data`; Prometheus data at `/var/lib/lab/prometheus-data` (24h retention).
- Access strictly via IAP TCP forwarding to `localhost:3000`.
- Admin password in GCP Secret Manager secret `lab-grafana-admin-password`.
- `deploy/gcp-vm/` is the only deployment and incident automation path.

## Incident facts

- INC-A: `FAULT_MODE=memory_leak`, sawtooth RSS growth, OOM restarts at the 128 MiB limit.
- INC-B: `FAULT_MODE=errors_latency`, about 40% `5xx` (32-47%), p95 about 2.2s, flat memory.

Use `deploy/gcp-vm/vm-incident.sh A`, `B`, or `none` for incident control and recovery.

## Prohibitions and secrets

- Do not introduce any other cloud, orchestrator, serverless platform, provisioning tool or alternate architecture. The only platform is the single GCP VM above.
- Do not restore files from git history that belong to an older design.
- Never commit passwords, tokens, keys, project IDs, or project numbers; use `<PROJECT_ID>` and `<PROJECT_NUMBER>`.

## Validation

- Run `scripts/check-repo.sh` before every PR (shell syntax, JSON, Markdown links, forbidden terms, no project IDs).
- Never claim live VM behavior from static checks alone.
