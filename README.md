# Grafana Notebooks SRE Stack on GCP

This repository deploys a disposable Grafana OSS/Prometheus incident investigation stack to GCP Cloud Run.
The deployment workflow targets project `psychic-expanse-250307` in `us-central1`.

The stack includes:

- Grafana OSS 13.3.0 with Notebooks and dashboard feature toggles
- Prometheus with a 6-hour in-memory/ephemeral retention policy
- An instrumented demo app with latency and error injection
- GitHub Actions deployment using Workload Identity Federation
- Scale-to-zero Cloud Run services in `us-central1`
- A seeded Grafana Notebook with a repeatable, induced payment API incident and captured metrics

Cloud Run's filesystem and services are ephemeral. Export Grafana Notebooks and Prometheus results to GitHub before teardown.

## Sample incident investigation

The deployment workflow seeds `docs/notebooks/payment-api-latency-incident.json` into Grafana's Notebooks UI, generates live baseline/incident/recovery HTTP traffic, and verifies Prometheus captured the incident counters before succeeding. The Notebook's panels query request counts and measured request durations from that run, not fixed example values. The induced incident is a controlled demo scenario, not production/customer telemetry. You can also inject failures manually with `/inject?phase=incident&latency_ms=350&error_rate=10`.

Cloud Run remains configured with `min-instances=0`. Grafana and Prometheus use ephemeral local storage, so notebook and time-series state can be lost when an instance is replaced or scales to zero. Take your screenshots and export any notebook edits before teardown.

## Grafana Notebooks

This repository uses **Grafana Notebooks** to capture structured incident investigations alongside live Prometheus queries:

- **INC-A — Memory Leak (`FAULT_MODE=memory_leak`):** Tracks sawtooth resident-memory growth, container restarts, and post-mitigation baseline stabilization.
- **INC-B — Error & Latency Spike (`FAULT_MODE=errors_latency`):** Tracks `5xx` error ratio, `p95` latency, and request rate by status to separate application/dependency faults from memory leaks.

See `docs/grafana-recovery-runbook.md` for IAP tunnel setup (`localhost:3000`), persistent mount notes, and admin recovery steps.

## Grafana screenshots

Browse the [notebook and dashboard screenshots](docs/notebooks/screenshots/README.md) for a visual walkthrough of the incident investigations.

## Deploy

Follow [SETUP_GCP.md](SETUP_GCP.md). The deployment workflow is at [.github/workflows/deploy.yml](.github/workflows/deploy.yml).
The project's RM50 monthly billing alert is already configured; deployment does not create another budget.

## Teardown

```bash
PROJECT_ID="<gcp-project-id>" ./scripts/teardown_gcp.sh
```
