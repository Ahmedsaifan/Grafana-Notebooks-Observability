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

### High level: who talks to what

```mermaid
flowchart LR
  you["You<br/>PC with gcloud + browser"]
  cs["Cloud Shell<br/>builds images, runs scripts"]
  subgraph gcp["Google Cloud project"]
    iap["Identity-Aware Proxy<br/>TCP forwarding"]
    sm[("Secret Manager<br/>lab-grafana-admin-password")]
    vm["lab-vm<br/>e2-micro, no external IP<br/>Grafana + Prometheus + demo-app + loadgen"]
  end
  you -- "IAP tunnel to localhost:3000" --> iap --> vm
  cs -- "docker load over IAP SSH" --> vm
  vm -- "reads password at boot" --> sm
```

Nothing is exposed to the internet. The firewall rule `allow-iap-lab` accepts only Google's IAP range (`35.235.240.0/20`) on tcp:22 and tcp:3000.

### Low level: inside the VM

```mermaid
flowchart TB
  subgraph vm["lab-vm: Container-Optimized OS, about 1 GB RAM + 1 GB swap file"]
    subgraph net["Docker network: lab"]
      l["loadgen<br/>48 MiB<br/>10 req/s"]
      d["demo-app :8080<br/>128 MiB, swap off<br/>FAULT_MODE=none / memory_leak / errors_latency"]
      p["prometheus :9090<br/>220 MiB<br/>scrape 15 s, 24 h / 2 GB retention"]
      g["grafana :3000<br/>320 MiB<br/>Prometheus datasource + Incident overview dashboard"]
    end
    gd[("/var/lib/lab/grafana-data<br/>SQLite: users, notebooks")]
    pd[("/var/lib/lab/prometheus-data<br/>TSDB")]
    pw[("/var/lib/lab/secrets/admin-password<br/>mode 0400, root only")]
  end
  l -- "HTTP" --> d
  p -- "scrape /metrics" --> d
  g -- "PromQL" --> p
  g --- gd
  p --- pd
  pw -- "bind mount, read-only<br/>GF_SECURITY_ADMIN_PASSWORD__FILE" --> g
```

| Container | Host port | Memory cap | Persistent data |
|---|---|---|---|
| grafana | 3000 (reachable only through the IAP firewall rule) | 320 MiB | `/var/lib/lab/grafana-data` |
| prometheus | 127.0.0.1:9090 | 220 MiB | `/var/lib/lab/prometheus-data` |
| demo-app | 127.0.0.1:8080 | 128 MiB, no swap, so a leak is OOM-killed | none |
| loadgen | none | 48 MiB | none |

### Boot and secret flow

```mermaid
sequenceDiagram
  participant S as startup.sh (runs at every boot)
  participant SM as Secret Manager
  participant D as Docker
  participant G as Grafana
  S->>SM: read lab-grafana-admin-password (VM service account, secretAccessor only)
  S->>S: write /var/lib/lab/secrets/admin-password atomically, mode 0400
  S->>D: start demo-app, loadgen, prometheus
  S->>D: start grafana with the file bind-mounted read-only
  D->>G: GF_SECURITY_ADMIN_PASSWORD__FILE
  S->>G: grafana cli admin reset-admin-password (same password every boot)
```

### Deploy and incident flow

1. `setup-vm.sh` (Cloud Shell) enables the APIs, builds three images, creates the secret, service account, firewall rule and VM.
2. It streams the images with `docker save | gzip | gcloud compute ssh ... "gunzip | sudo docker load"`, then runs `startup.sh` on the VM. There is no container registry.
3. `vm-incident.sh A|B` re-runs only the demo-app step of `startup.sh` with a different `FAULT_MODE`, holds it for the duration, then reverts and prints the UTC window and PromQL.
4. `seed-notebooks.sh` POSTs the two notebook JSON files to Grafana's notebooks API through the tunnel.

### The two incidents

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

## Incident Response (Auto-Triage, Approve-to-Fix)

See [docs/incident-response-flow.md](docs/incident-response-flow.md) for the Grafana alerting rules (`deploy/gcp-vm/grafana/provisioning/alerting/`), idempotent remediation script (`deploy/gcp-vm/remediate.sh`), and approval-gated workflow (`.github/workflows/incident-remediation.yml`).
