# Capture session: real data for the README screenshots

Notebook data lives in Grafana's database and metrics live in Prometheus. If either sits on storage that disappears (Cloud Run scaled to zero), the notebook and the data vanish. So do the whole capture in **one sitting on storage that persists** (a local k3d cluster or the e2-micro VM), then export and tear down. Plan about 45 minutes.

## 0. Start the lab (pick one)
- **Local:** [local-validation.md](local-validation.md), steps 1 to 5. Needs `scripts/port-forward.sh` for `http://localhost:3000`.
- **GCP VM:** [gcp-vm-lab.md](gcp-vm-lab.md). Keep the VM running for the whole session.

Wait about 10 minutes after start so the dashboard shows a healthy baseline.

## The four screenshots the README uses
| File in `docs/images/` | What it shows |
|---|---|
| `inc-a-dashboard.png` | **Incident overview (demo-app)** for INC-A, UTC, range 19:10 to 19:40 on 2026-12-19 |
| `inc-a-notebook.png` | the `INC-A memory leak` notebook: question, memory vs limit chart, restarts chart, root cause |
| `inc-b-dashboard.png` | the same dashboard for INC-B, UTC, range 10:40 to 11:05 on 2026-12-20 |
| `inc-b-notebook.png` | the `INC-B error spike and latency` notebook: p95 chart, 5xx ratio chart, root cause |

Other images are optional extras; put them in `docs/images/` too and link them from the worked examples, not the README.

## 1. Baseline (optional)
Open **Dashboards > Incident overview (demo-app)**, time range "Last 30 minutes", timezone UTC, and wait about 10 minutes so the healthy baseline is visible.

## 2. Start the incident and keep notes
Local: `scripts/trigger-incident.sh A --duration 600`. VM: `deploy/gcp-vm/vm-incident.sh A --duration 600`.
Copy the printed UTC window. While it runs (minutes 3 to 8) the dashboard shows the fault. Capture it with the absolute window set, after the run if needed, but **before Prometheus's 24 hour retention drops the data**.

## 3. Build the Notebook during or right after the incident
Follow [notebook-postmortem-template.md](notebook-postmortem-template.md). Set the absolute UTC window, add the PromQL cells, write the root cause text.
Save the finished notebook as `docs/images/inc-a-notebook.png` (or `inc-b-notebook.png`) and the dashboard for the same window as `inc-a-dashboard.png` (or `inc-b-dashboard.png`).

## 4. After mitigation
Wait 3 minutes after the script reverts and check that the charts return to normal before you capture.

## 5. Export before you tear down
```bash
export GRAFANA_TOKEN=...   # service account token with notebooks:read, never commit it
scripts/export-notebooks.sh
```
This writes JSON into `docs/notebooks/exports/`. The export is untested against a real Grafana 13.3 (the API is v2beta1 public preview). If it fails, say so in the README and rely on the screenshots.

## 6. Check every image before committing
- No password, token or secret value in view. No browser tabs or bookmarks with personal data.
- Showing `localhost:3000` is fine. Don't show a Cloud Run or VM URL with a project number.
- Time axis visibly UTC and inside the incident window.

## 7. Tear down
Local: `scripts/cleanup.sh --local --yes` and `k3d cluster delete evidence-lab`. VM: `deploy/gcp-vm/teardown-vm.sh --yes`.

## 8. Reference them in the README
```markdown
![Notebook investigating a memory leak](docs/images/inc-a-notebook.png)
Full write-up: [docs/worked-example-memory-leak.md](docs/worked-example-memory-leak.md). Lab-generated traffic, real Prometheus measurements.
```
