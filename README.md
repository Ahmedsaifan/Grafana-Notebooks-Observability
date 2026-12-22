# Grafana Notebooks Observability Lab

A single-node incident-investigation lab on GCP Compute Engine. Grafana OSS 13.3.0, Prometheus, `demo-app`, and a load generator run as Docker containers on one e2-micro VM named `lab-vm` in us-central1-a.

Grafana state and Notebooks persist in /var/lib/lab/grafana-data across container restarts and VM reboots. Operators reach Grafana only through IAP TCP &lt;PROJECT_ID&gt; forwarding:
```bash
gcloud compute start-iap-tunnel lab-vm 3000 \
  --local-host-port=127.0.0.1:3000 \
  --zone=us-central1-a \
  --project=project_id
```
