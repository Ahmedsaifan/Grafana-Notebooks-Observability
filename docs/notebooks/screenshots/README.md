# Grafana Screenshots

These screenshots show the Grafana notebooks and dashboard used to investigate two controlled demo incidents. The metrics are from the project’s instrumented demo app, not production or customer telemetry.

## Notebook library

The Grafana Notebooks page contains both incident investigations.

![Grafana Notebooks page listing the INC-A memory leak and INC-B error spike and latency investigations](01-notebooks-overview.png)

## INC-A: memory leak

The notebook plots resident memory during the injected memory leak, supporting the investigation of repeated application restarts.

![INC-A notebook showing memory growth during the injected memory leak](02-inc-a-memory-leak-notebook.png)

## INC-B: error spike and latency

The dashboard shows elevated 5xx errors and latency while the fault is active, alongside request rate and memory panels.

![INC-B incident dashboard showing elevated 5xx error ratio and latency](03-inc-b-incident-dashboard.png)

The notebook records the PromQL evidence, root cause, mitigation, and follow-up action items for the same incident.

![INC-B notebook documenting the error spike and latency investigation](04-inc-b-error-spike-notebook.png)

## Recovery setup

The recovery runbook targets the `lab-vm` Compute Engine instance in `us-central1-a`.

![Google Cloud VM instances page showing the running lab-vm instance in us-central1-a](05-lab-vm-instance.png)

The Grafana admin credential is stored in Secret Manager under `lab-grafana-admin-password`; never share or screenshot the secret value itself.

![Google Cloud Secret Manager listing the lab-grafana-admin-password secret without exposing its value](06-grafana-admin-secret.png)
