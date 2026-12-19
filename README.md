# Grafana Notebooks SRE Stack on GCP

This repository deploys a disposable Grafana OSS/Prometheus incident investigation stack to GCP Cloud Run.
The deployment workflow targets project `psychic-expanse-250307` in `us-central1`.

The stack includes:

- Grafana OSS 13.3.0 with Notebooks and dashboard feature toggles
- Prometheus with a 6-hour in-memory/ephemeral retention policy
- An instrumented demo app with latency and error injection
- GitHub Actions deployment using Workload Identity Federation
- Scale-to-zero Cloud Run services in `us-central1`
- A seeded Grafana Notebook with a repeatable, synthetic payment API incident

Cloud Run's filesystem and services are ephemeral. Export Grafana Notebooks and Prometheus results to GitHub before teardown.

## Sample incident investigation

The deployment workflow seeds `docs/notebooks/payment-api-latency-incident.json` into Grafana's Notebooks UI. It includes a timeline, root-cause analysis, and Prometheus panels for a 1,000-request baseline and a 1,000-request incident phase. The fixture is synthetic and repeatable; it is not production telemetry. The app also exposes live per-instance request/error counters and supports manual failure injection at `/inject?latency_ms=500&error_rate=10`.

Cloud Run remains configured with `min-instances=0`. Grafana and Prometheus use ephemeral local storage, so notebook and time-series state can be lost when an instance is replaced or scales to zero. The deployment seeds the example notebook again on each deploy; export any edits you want to keep.

## Deploy

Follow [SETUP_GCP.md](SETUP_GCP.md). The deployment workflow is at [.github/workflows/deploy.yml](.github/workflows/deploy.yml).
The project's RM50 monthly billing alert is already configured; deployment does not create another budget.

## Teardown

```bash
PROJECT_ID="<gcp-project-id>" ./scripts/teardown_gcp.sh
```
