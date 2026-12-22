# ADR 0003: Cloud Run hosts only the demo app

**Status:** accepted for the demo app. The Grafana/Prometheus part is superseded on GCP by [ADR 0004](0004-free-vm-hosts-the-full-lab-on-gcp.md)

**Context.** The GCP path targets the Always Free tier: scale to zero, at most 2 instances, request-based billing. Cloud Run's filesystem is temporary and instances come and go. Prometheus and Grafana need a persistent disk and a long-running process.

**Decision.** Only `demo-app` is deployed to Cloud Run. Prometheus and Grafana stay on Kubernetes (k3d locally, an ephemeral EKS cluster for the AWS design).

**Consequences.**
- The demo app stays inside the free tier and is stateless.
- On GCP, observe the service with Cloud Monitoring (included in the free tier).
- Running Grafana on Cloud Run anyway is possible for a demo but needs `max-instances=1`, all configuration provisioned from files, and an expectation that sessions and notebooks reset on every cold start. For anything persistent, use an external Postgres. `min-instances=1` is not a fix: an idle instance is billed.
