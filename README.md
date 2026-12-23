# Grafana Notebooks Observability Lab

Investigate two induced incidents with **Grafana 13.3 Notebooks** and real Prometheus measurements, on one free GCP VM. Grafana OSS 13.3.0, Prometheus, a small Python `demo-app` and a load generator run as four Docker containers on an `e2-micro` named `lab-vm` in `us-central1-a`. Nothing is exposed to the internet: you reach Grafana through an IAP tunnel.

> The traffic comes from this repo's own `loadgen`. The incidents are **lab exercises, not production data**.

## What it looks like

![Incident overview dashboard during INC-B](docs/images/incident-dashboard.png)
*Incident overview dashboard, INC-B window (2026-12-20 10:40 to 11:05 UTC): 5xx ratio and p95 latency rise while memory stays flat.*

![INC-A notebook: memory leak](docs/images/inc-a-notebook.png)
*INC-A: memory climbs to the 128 MiB limit, the container is OOM-killed and restarts.*

![INC-B notebook: errors and latency](docs/images/inc-b-notebook.png)
*INC-B: about 40% of requests fail with HTTP 500 and p95 latency rises from about 0.05 s to about 2.2 s.*

Write-ups: [INC-A memory leak](docs/worked-example-memory-leak.md), [INC-B errors and latency](docs/worked-example-errors-latency.md).

## Architecture

```mermaid
flowchart LR
  pc["Your PC<br/>gcloud + browser"] -- "IAP tunnel to localhost:3000" --> vm
  subgraph vm["lab-vm (e2-micro, no external IP)"]
    direction TB
    g["grafana 13.3.0<br/>/var/lib/lab/grafana-data"]
    p["prometheus<br/>/var/lib/lab/prometheus-data, 24h"]
    d["demo-app :8080<br/>fault injection"]
    l["loadgen<br/>10 req/s"]
    l --> d
    p -- scrape --> d
    g -- query --> p
  end
  sm[("Secret Manager<br/>lab-grafana-admin-password")] -- "read at boot" --> vm
```

| Incident | `FAULT_MODE` | What you see |
|---|---|---|
| INC-A | `memory_leak` | RSS sawtooth up to 128 MiB, OOM kill, restarts |
| INC-B | `errors_latency` | about 40% 5xx, p95 about 2.2 s, memory flat |

## Run it

All from the repository root in **Cloud Shell**. Full guide: [docs/gcp-vm-lab.md](docs/gcp-vm-lab.md).

```bash
gcloud config set project <PROJECT_ID>
DRY_RUN=1 deploy/gcp-vm/setup-vm.sh    # print every command, change nothing
deploy/gcp-vm/setup-vm.sh              # about 10 minutes
```

Open Grafana from a computer with gcloud and a browser (Cloud Shell's Web Preview does not work):

```bash
gcloud compute start-iap-tunnel lab-vm 3000 \
  --local-host-port=localhost:3000 \
  --zone=us-central1-a \
  --project=<PROJECT_ID>
```

Browse to `http://localhost:3000`, user `admin`. The password is in Secret Manager as `lab-grafana-admin-password`; read it in the Cloud Console and never paste it anywhere.

```bash
deploy/gcp-vm/vm-incident.sh A    # memory leak, 10 minutes, then reverts
deploy/gcp-vm/vm-incident.sh B    # errors + latency
deploy/gcp-vm/seed-notebooks.sh   # recreate the two example notebooks
scripts/export-notebooks.sh       # export notebooks to JSON before teardown
deploy/gcp-vm/teardown-vm.sh --yes
```

Prometheus keeps 24 hours, so charts for an old incident go empty. Export or screenshot first.

## Tested and not tested

- **Tested on a real VM:** setup, both incidents, a VM reset (Grafana comes back with its password), seeding both notebooks (HTTP 201, all four charts render), IAP access.
- **Tested statically (`scripts/check-repo.sh`):** shell syntax, JSON/YAML, Markdown links, banned terms, no project IDs or secrets.
- **Not tested:** a second setup from a clean project; the `repo-checks` workflow on GitHub; the Notebooks export script against the live API.
- **Known limits:** one VM in one zone, no high availability. The Notebooks API is public preview (v2beta1) and may change.

## Repository layout

```text
README.md  PROJECT_SPEC.md  CLAUDE.md
.github/        copilot-instructions.md, dependabot.yml, workflows/repo-checks.yml
demo-app/       app.py (server and loadgen), Dockerfile, README.md
deploy/gcp-vm/  setup-vm.sh, startup.sh, vm-incident.sh, seed-notebooks.sh, teardown-vm.sh
                Dockerfile.grafana, Dockerfile.prometheus
                grafana/ (grafana.ini, provisioning, dashboards)
                prometheus/ (prometheus.yml, rules.yml)
                notebooks/ (inc-a-memory-leak.json, inc-b-errors-latency.json)
docs/           gcp-vm-lab.md, grafana-recovery-runbook.md, notebook-postmortem-template.md,
                verification-checklist.md, screenshot-session.md, worked-example-*.md,
                adr/ (0001, 0002, 0004), images/ (3 screenshots), notebooks/exports/, postmortems/
scripts/        export-notebooks.sh, check-repo.sh
```

## Rules for contributors and AI assistants

Read [PROJECT_SPEC.md](PROJECT_SPEC.md) first. Use `<PROJECT_ID>` and `<PROJECT_NUMBER>` placeholders, never commit secrets or database files, and run `scripts/check-repo.sh` before every PR.
