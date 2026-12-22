# Run the full incident lab on one free GCP VM

This is the GCP path that produces **real incident data**: demo-app running and breaking, Prometheus scraping it, Grafana 13.3 with a ready-made dashboard, and Notebooks you write from it. Cloud Run cannot do this: Prometheus needs a disk and a steady scrape, and Cloud Run scales to zero and loses its disk ([ADR 0003](adr/0003-cloud-run-hosts-only-demo-app.md)).

> **Status:** written and statically checked (shell syntax, dry-run of every command, flags checked against the gcloud CLI, dashboard JSON parsed). **Not yet run on a real VM.** Treat the first run as the test and send back anything that fails.

## What you get

```
laptop / Cloud Shell ──IAP tunnel──► e2-micro VM (no external IP)
                                      ├─ grafana     :3000   (SQLite on the VM disk, survives reboots)
                                      ├─ prometheus  :9090   (24h retention, localhost only)
                                      ├─ demo-app    :8080   (fault injection)
                                      └─ loadgen             (10 req/s so graphs always have data)
```

## Free-tier shape (checked against Google's free-features page)

| Item | Setting | Why |
|---|---|---|
| VM | 1 x e2-micro in us-central1 | Always Free: one e2-micro per month in us-west1, us-central1 or us-east1 |
| Disk | 30 GB **pd-standard** | Free allowance is 30 GB-months of *standard* disk; the default Balanced disk is billed |
| External IP | **none** | The free-features page does not list external IPv4 addresses as free, so none is attached. Access is by IAP tunnel |
| Egress | about nothing | 1 GB per month free; the images travel *into* the VM, and nothing leaves it except the IAP tunnel traffic you view |
| Registry | none | The images are built in Cloud Shell and streamed to the VM with `docker load` over the IAP tunnel, so there is no Artifact Registry storage to bill or clean up |
| Logging agent | off | Saves RAM; nothing here needs it |

**Memory is the risk.** The VM has about 1 GB. The containers are capped (Grafana 320 MB, Prometheus 220 MB, demo-app 128 MB, loadgen 48 MB) and the VM gets a 1 GB swap file. If `free -m` on the VM shows little headroom or Grafana restarts, tell me and I will lower the retention or the caps.

## Steps

All from the repository root in **Cloud Shell**.

```bash
# 1. Print every command without running anything
DRY_RUN=1 deploy/gcp-vm/setup-vm.sh

# 2. Run it (about 10 minutes: three image builds, the VM, then about 400 MB streamed to it)
deploy/gcp-vm/setup-vm.sh

# 3. Check the four containers are up
gcloud compute ssh lab-vm --zone us-central1-a --tunnel-through-iap --command "sudo docker ps"
```

If SSH over IAP says permission denied, grant yourself `roles/iap.tunnelResourceAccessor`. If it says the firewall blocks it, check the `allow-iap-lab` rule exists.

### Open Grafana

Grafana is configured for `http://localhost:3000` (cookies are strict and secure, which browsers accept on localhost). That means the tunnel must end on **localhost**, so run it on a computer with gcloud installed (your Windows 10 Git Bash is fine):

```bash
gcloud compute start-iap-tunnel lab-vm 3000 --local-host-port=localhost:3000 --zone us-central1-a
```

Then open `http://localhost:3000` in Chrome or Firefox. User `admin`; the password is in Secret Manager under `lab-grafana-admin-password`. Read it in the Cloud Console (Security > Secret Manager > the secret > latest > View secret value), and don't paste it anywhere. Cloud Shell's Web Preview will not work: it serves Grafana from a different hostname than `root_url`, which brings back the logout problem.

Open **Dashboards > Incident overview (demo-app)**. The healthy baseline shows about 10 req/s, no 5xx, latency under 100 ms and a flat memory line.

## Run an incident

```bash
deploy/gcp-vm/vm-incident.sh A    # memory leak: memory climbs to the limit, container is OOM-killed and restarts
deploy/gcp-vm/vm-incident.sh B    # 40% HTTP 500 and about 800 ms extra latency
```

Each run holds the fault for 10 minutes (`--duration 600`), reverts, then prints the **absolute UTC window** and the **PromQL** for your notebook. Ctrl-C also reverts. `vm-incident.sh none` clears a fault if something was interrupted.

## Write the Notebook (this part is yours)

The notebook is not pre-filled on purpose: the point of the project is that the on-call engineer writes it while investigating. A notebook is the investigation record, and the dashboard is just where you start.

1. In Grafana, open **Notebooks**, create one, and name it after the incident (for example `INC-A memory leak`).
2. Follow [notebook-postmortem-template.md](notebook-postmortem-template.md): **Question > Absolute UTC window > PromQL evidence > Root cause > Mitigation > Action items**.
3. Set the notebook's time range to the absolute window the script printed.
4. Add one PromQL cell per query from the script output. For Scenario A you should see the memory line hit the limit while `changes(process_start_time_seconds[5m])` goes above 0. For Scenario B the 5xx ratio rises to about 0.4 and p95 latency to about a second.
5. Export it before the 24h retention expires: `GRAFANA_TOKEN=... scripts/export-notebooks.sh` (the Notebooks API is v2beta1 and public preview).
6. Then run the checks in [verification-checklist.md](verification-checklist.md), such as the one proving a locked time range does **not** keep its data once Prometheus retention expires.

## Recreate the notebooks from the repo (optional, best effort)
Notebooks live inside Grafana's database, so a rebuilt VM starts with none. `deploy/gcp-vm/seed-notebooks.sh` creates the two incident notebooks from `deploy/gcp-vm/notebooks/*.json` through Grafana's notebooks API (`/apis/dashboard.grafana.app/v2beta1/.../notebooks`).

```bash
deploy/gcp-vm/seed-notebooks.sh --dry-run   # validate the JSON, contact nothing
deploy/gcp-vm/seed-notebooks.sh             # needs the IAP tunnel on localhost:3000
```

It reads the admin password from Secret Manager and passes it to curl on stdin, so it is never printed. Re-running skips notebooks that already exist.

**Tested:** the script logic against a local stub server (success, re-run, wrong password, no tunnel). **Not tested:** against the live VM. The JSON shape is copied from a payload that a Cloud Run workflow log reported as created on Grafana 13.3.0; that log did not print the HTTP status and nothing confirmed the notebook rendered in the UI. The API is public preview and can change. The charts only have data while Prometheus still holds the incident window (24 h retention), so re-run an incident (`vm-incident.sh`) and edit the time range in the JSON, or the charts will be empty.

If you already built the notebooks by hand, rename or delete them first, or you will have two with the same title.

## Cost safety

- Leave it running: it fits inside the free e2-micro hours.
- Check once: **Billing > Reports**, group by SKU. You should see no external IP, no Balanced disk and no NAT.
- Remove everything: `deploy/gcp-vm/teardown-vm.sh --yes` (run without `--yes` first to see what it deletes).
- The old Cloud Run Grafana and Prometheus services are no longer needed: `gcloud run services delete grafana-notebooks --region us-central1` and the same for `grafana-notebooks-prometheus`.

## Troubleshooting

- **Grafana is missing after a reboot** (`docker ps` shows three containers). The password file did not exist when Docker restarted the container, so Docker created a *directory* where the file should be. `deploy/gcp-vm/startup.sh` now keeps the file at `/var/lib/lab/secrets/admin-password` (mode 0400, owner 472) and removes a stray directory. To apply it to a running VM: `gcloud compute instances add-metadata lab-vm --zone us-central1-a --metadata-from-file startup-script=deploy/gcp-vm/startup.sh`, then run the script once over SSH, as in the setup output.
- **`gcloud` says the project is empty.** Cloud Shell forgot it: `gcloud config set project psychic-expanse-250307`.
- **Docker push to Artifact Registry says "connection refused".** This lab does not use a registry; images are streamed with `docker load`.

## Known limits

- One VM, one zone: no high availability, and a zone outage means downtime.
- Restart evidence comes from `changes(process_start_time_seconds)`. The Kubernetes metrics in the other docs (`kube_pod_container_status_*`) do not exist here.
- IAP tunnels need gcloud on the machine you browse from.
- Not yet run on a live VM.
