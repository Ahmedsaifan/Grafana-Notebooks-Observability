# Capture session: real data for the README screenshots

Notebook data lives in Grafana's database and metrics live in Prometheus, which keeps only 24 hours. Do the whole capture in **one sitting** on the lab VM, then export. Plan about 45 minutes.

## 0. Start the lab
Follow [gcp-vm-lab.md](gcp-vm-lab.md) and keep the VM running for the whole session. Open the IAP tunnel on your PC and browse to `http://localhost:3000`. Wait about 10 minutes after start so the dashboard shows a healthy baseline.

## The screenshots the README uses
| File in `docs/images/` | What it shows |
|---|---|
| `incident-dashboard.png` | **Incident overview (demo-app)** for INC-B, UTC, range 10:40 to 11:05 on 2026-12-20 (error ratio and p95 latency rise; memory flat) |
| `inc-a-notebook.png` | the `INC-A memory leak` notebook: question, memory vs limit chart, restarts chart, root cause |
| `inc-b-notebook.png` | the `INC-B error spike and latency` notebook: p95 chart, 5xx ratio chart, root cause |
| `grafana-alert-rules-provisioned.png` | the four alert rules loaded as **Provisioned** |
| `alert-rules-resolved.png` | the four alert rules Normal after remediation |
| `inc-a-alert-rule-normal.png` | the `INC-A memory near limit` rule detail, Normal |
| `inc-a-notebook-solved.png` | the INC-A notebook on a healthy time range |
| `inc-b-notebook-solved.png` | the INC-B notebook on a healthy time range |

Other images are optional extras; put them in `docs/images/` and link them from the worked examples, not the README.

## 1. Start the incident and keep notes
`deploy/gcp-vm/vm-incident.sh A --duration 600` (or `B`). Copy the printed UTC window. Capture the dashboard with the absolute window set, **before Prometheus's 24 hour retention drops the data**.

## 2. Build or seed the Notebook
Either follow [notebook-postmortem-template.md](notebook-postmortem-template.md) by hand, or run `deploy/gcp-vm/seed-notebooks.sh` and edit the time range to your window. Add the PromQL cells and write the root cause text.

## 3. After mitigation
Wait 3 minutes after the script reverts and check that the charts return to normal before you capture.

## 4. Export before you tear down
```bash
export GRAFANA_TOKEN=...   # service account token with notebooks:read, never commit it
scripts/export-notebooks.sh
```
This writes JSON into `docs/notebooks/exports/`. The Notebooks API is v2beta1 public preview and may change. If the export fails, rely on the screenshots.

## 5. Check every image before committing
- No password, token or secret value in view. No browser tabs or bookmarks with personal data, no email address.
- Showing `localhost:3000` is fine. Don't show a URL that contains a project number.
- Time axis visibly UTC and inside the incident window.
- Crop or avoid the **Fault active** tile if the dashboard on the VM predates the fix in `deploy/gcp-vm/grafana/dashboards/incident-overview.json`.

## 6. Tear down (optional)
`deploy/gcp-vm/teardown-vm.sh --yes`

## 7. Reference them in the README
```markdown
![Notebook investigating a memory leak](docs/images/inc-a-notebook.png)
Full write-up: [worked-example-memory-leak.md](docs/worked-example-memory-leak.md). Lab-generated traffic, real Prometheus measurements.
```
