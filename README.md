# Grafana Notebooks Observability

## Primary deployment: Grafana on a Compute Engine VM

The primary deployment documented here is Grafana running on the `e2-micro` Compute Engine VM `lab-vm` in `us-central1-a`. Access Grafana through an Identity-Aware Proxy (IAP) tunnel to `localhost:3000`; this does not expose a public Grafana endpoint.

From a workstation with `gcloud` access, start the tunnel and leave it running:

```bash
gcloud compute start-iap-tunnel lab-vm 3000 \
  --local-host-port=127.0.0.1:3000 \
  --zone=us-central1-a \
  --project=<PROJECT_ID>
```

Then open <http://localhost:3000>. For VM recovery, persistent mount details, and admin credential recovery, see the [Grafana recovery runbook](docs/grafana-recovery-runbook.md).

Grafana's data is stored on the VM under `/var/lib/lab/grafana-data`. The admin password is retrieved from Secret Manager at boot and mounted from `/var/lib/lab/secrets/admin-password`. Never include the password itself in documentation, logs, or screenshots.

## Notebooks and data backups

The notebooks are the important, small artifacts to preserve. Prometheus time-series data is disposable and does not need to be backed up for this project.

The recommended backup is to export Grafana notebooks into the repository under [`docs/notebooks/`](docs/notebooks/). The intended helper is `scripts/export-notebooks.sh`, but that script is **not currently present in this repository**; notebook export automation has not been run or verified here. The checked-in [notebook JSON](docs/notebooks/payment-api-latency-incident.json) is a repository artifact, not proof that a notebook is automatically seeded into a live Grafana instance.

An occasional copy of Grafana's database may be useful for local recovery. Keep any database copy on your own computer: **do not commit `grafana-backup.db` or other Grafana database files to GitHub.** They can contain user data and hashed credentials.

## Screenshots

The [Grafana screenshots](docs/notebooks/screenshots/) show the notebook library, two incident investigations, dashboard, VM instance, and Secret Manager secret listing. They are visual evidence of the displayed UI, not automated deployment or recovery test results.

## Not recommended: Cloud Run for persistent Grafana data

This repository also contains Cloud Run deployment material, but Cloud Run's local filesystem is ephemeral and can be lost when an instance is replaced or scales to zero. Do not rely on it to preserve Grafana notebooks or database state. Prometheus data is disposable. Durable notebook persistence on Cloud Run has not been tested or established here; use the VM deployment for the primary setup.

## What was not tested

This README documents the observed VM/Grafana setup and the recommended operating practices. It does not claim that clean-room VM provisioning, automated notebook export, database restore, or reboot recovery has been tested end to end. Cloud Run persistence was not tested and is not recommended.
