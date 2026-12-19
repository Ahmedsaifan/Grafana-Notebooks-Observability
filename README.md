# Grafana Notebooks SRE Stack on GCP

This repository deploys a disposable Grafana OSS/Prometheus incident investigation stack to GCP Cloud Run.

The stack includes:

- Grafana OSS 13.3.0 with Notebooks and dashboard feature toggles
- Prometheus with a 6-hour in-memory/ephemeral retention policy
- An instrumented demo app with latency and error injection
- GitHub Actions deployment using Workload Identity Federation
- Scale-to-zero Cloud Run services in `us-central1`

Cloud Run's filesystem and services are ephemeral. Export Grafana Notebooks and Prometheus results to GitHub before teardown.

## Deploy

Follow [SETUP_GCP.md](SETUP_GCP.md). The deployment workflow is at [.github/workflows/deploy.yml](.github/workflows/deploy.yml).

## Teardown

```bash
PROJECT_ID="<gcp-project-id>" ./scripts/teardown_gcp.sh
```
