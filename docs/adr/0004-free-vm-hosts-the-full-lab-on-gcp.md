# ADR 0004: A free e2-micro VM hosts the full lab on GCP

**Status:** accepted. **Supersedes** the Grafana/Prometheus parts of ADR 0003 for GCP.

**Context.** Grafana Cloud Run services lost sessions, dashboards and notebooks, because Cloud Run scales to zero and uses an ephemeral disk. Prometheus on Cloud Run cannot scrape on a schedule and keeps no data. A notebook filled with real incident data needs storage that persists.

**Decision.** Run Grafana, Prometheus, `demo-app` and `loadgen` as four containers on one Always Free e2-micro in us-central1: 30 GB standard disk, no external IP, reached only through an IAP tunnel to `localhost:3000`. Images are built in Cloud Shell and streamed to the VM with `docker load`, because Artifact Registry pushes from Cloud Shell were unreliable and a registry adds storage to bill. The admin password comes from Secret Manager into a root-only file on the persistent disk.

**Consequences.**
- Notebooks survive stops and reboots. Prometheus keeps 24 hours.
- One VM in one zone: no high availability.
- 1 GB of RAM is tight; containers are memory-capped and the VM has swap.
- The password file must exist before Docker restarts Grafana at boot (see `deploy/gcp-vm/startup.sh`). A missing bind-mount source makes Docker create a directory there.
- Cloud Run still hosts only the stateless `demo-app` through the GitHub Actions workflow.
