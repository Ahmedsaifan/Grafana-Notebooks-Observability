# Grafana Notebooks Observability Lab

Investigate two induced incidents with **Grafana 13.3 Notebooks** and real Prometheus measurements, on one free GCP VM. Grafana OSS 13.3.0, Prometheus, a small Python `demo-app` and a load generator run as four Docker containers on an `e2-micro` named `lab-vm` in `us-central1-a`. Nothing is exposed to the internet: you reach Grafana through an IAP tunnel.

> The traffic comes from this repo's own `loadgen`. The incidents are **lab exercises, not production data**.

## Incident response

In the incident lifecycle, **alerts detect anomalies first and initiate investigation inside a Grafana Notebook.** An alert signals that a threshold was breached and narrows the scope, while the Notebook provides reproducible evidence of root cause. *(This README presents the alerting and incident-response layer first, followed by the Notebook artifacts and screenshots.)*

### The four alert rules

Grafana loads them at start-up from `deploy/gcp-vm/grafana/provisioning/alerting/`. Find them in Grafana under **Alerting → Alert rules → Grafana-managed → Incident lab → incident-lab**. They are evaluated every 10 seconds and show as **Provisioned** (read-only in the UI).

| Rule | Incident | Fires when | Expression | For |
|---|---|---|---|---|
| `INC-A memory near limit` | INC-A | memory above 110 MiB (limit 128 MiB) | `max_over_time(process_resident_memory_bytes{job="demo-app"}[2m])` > 115343360 | 0s |
| `INC-A demo-app restarted` | INC-A | the process restarted in the last 5 minutes | `changes(process_start_time_seconds{job="demo-app"}[5m])` > 0 | 0s |
| `INC-B 5xx ratio above 10%` | INC-B | more than 10% of requests return 5xx | `(sum(rate(http_requests_total{job="demo-app",status=~"5.."}[1m])) or vector(0)) / sum(rate(http_requests_total{job="demo-app"}[1m]))` > 0.10 | 30s |
| `INC-B p95 latency above 1s` | INC-B | p95 latency above 1 second | `histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket{job="demo-app"}[1m])))` > 1.0 | 30s |

Each rule is labelled `incident` (INC-A or INC-B), `severity` and `service=demo-app`. A rule goes Normal → Pending → Firing.

The contact point is a placeholder that delivers nowhere, because the lab keeps no secrets in Git. The alert **state** is still visible in the Grafana UI, and Grafana logs a failed delivery to the placeholder.

### Flow

1. **Alert fires.** Open **Alerting → Alert rules**. The rule name tells you the incident and the signal. Note the time it started firing.
2. **Triage.** Open **Dashboards → Incident overview (demo-app)**. Check which signal moved: memory and restarts point to INC-A, error ratio and latency point to INC-B.
3. **Investigate in a Notebook.** Create or seed an incident Notebook. Set the absolute UTC window from the alert's start time, with 5 minutes of padding before and 10 after. Add PromQL cells using the same expressions as the rules, then write the root cause. Both INC-A rules firing together means a memory leak ending in an OOM restart. Both INC-B rules firing means errors and latency together. One rule alone is a lead, not a conclusion.
4. **Mitigate.** In the lab, return `demo-app` to healthy with `deploy/gcp-vm/vm-incident.sh none`.
5. **Verify.** The rules return to Normal, `/health` returns 200, and the Prometheus targets are up. The charts should return to baseline within a few minutes.
6. **Silences (planned drills).** When you start an incident on purpose with `vm-incident.sh`, create a silence under **Alerting → Silences** with the matcher `incident = INC-A` (or `INC-B`) and expire it when the drill ends. A silence mutes notifications only. The rules still evaluate and still show Firing.
7. **Post-incident notes.** Finish the Notebook with root cause, mitigation and action items ([template](docs/notebook-postmortem-template.md)). Record the UTC window, the rules that fired, and the gap between the incident start and the alert firing. Export before Prometheus's 24 hours run out: `scripts/export-notebooks.sh`.

## What it looks like

![Incident overview dashboard during INC-B](docs/images/incident-dashboard.png)
*Incident overview dashboard, INC-B window (2026-12-20 10:40 to 11:05 UTC): 5xx ratio and p95 latency rise while memory stays flat.*

![Grafana Alerting, Alert rules: the four provisioned rules under Incident lab](docs/images/grafana-alert-rules-provisioned.png)

*Grafana alerting rules provisioned from `deploy/gcp-vm/grafana/provisioning/alerting/` (`INC-A` memory/leak and `INC-B` latency/5xx rules).*

![INC-A notebook: memory leak](docs/images/inc-a-notebook.png)
*INC-A: memory climbs to the 128 MiB limit, the container is OOM-killed and restarts.*

![INC-B notebook: errors and latency](docs/images/inc-b-notebook.png)
*INC-B: about 40% of requests fail with HTTP 500 and p95 latency rises from about 0.05 s to about 2.2 s.*

Write-ups: [INC-A memory leak](docs/worked-example-memory-leak.md), [INC-B errors and latency](docs/worked-example-errors-latency.md).

## Architecture

### High level: who talks to what

![High level architecture: who talks to what](docs/images/arch-high-level.jpeg)
*Keyless IAP access to `lab-vm` and boot-time secret retrieval from Secret Manager (`<PROJECT_ID>`).*

Nothing is exposed to the internet. The firewall rule `allow-iap-lab` accepts only Google's IAP range (`35.235.240.0/20`) on tcp:22 and tcp:3000.

### Low level: inside the VM

![Low level architecture: inside lab-vm](docs/images/arch-low-level.jpeg)
*Container-Optimized OS layout showing `demo-app`, `loadgen`, Prometheus, Grafana, and IAP forwarding.*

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

## Troubleshooting

### IAP tunnel fails with `4003: failed to connect to backend` on port 3000

**Symptom.** `gcloud compute start-iap-tunnel lab-vm 3000 ...` starts, then the browser shows nothing and gcloud logs `4003: failed to connect to backend`.

**Cause.** Grafana was published on the VM's loopback only (`-p 127.0.0.1:3000:3000`). IAP connects to the VM's internal address, not to loopback, and the kernel does not route outside traffic to loopback (`net.ipv4.conf.all.route_localnet = 0`), so nothing was listening where IAP connected.

**Fix.** Publish the port on all addresses: `-p 3000:3000` (already set in `deploy/gcp-vm/startup.sh`). This is still not public: the VM has no external IP, and the firewall rule `allow-iap-lab` admits only Google's IAP range, `35.235.240.0/20`, on tcp:22 and tcp:3000. Leave `route_localnet` at its default of 0.

**Check.** On the VM, `sudo docker port grafana 3000` should show `0.0.0.0:3000`, not `127.0.0.1:3000`.

**On Windows**, open the tunnel from the **Google Cloud SDK Shell**:

```bash
gcloud compute start-iap-tunnel lab-vm 3000 --local-host-port=localhost:3000 --zone=us-central1-a --project=<PROJECT_ID>
```

Wait for `Listening on port [3000]`, then browse to `http://localhost:3000`. Use `localhost`, not `127.0.0.1`, because Grafana's `root_url` is `http://localhost:3000/`. Don't forward the port with `gcloud compute ssh -- -L ...` on Windows: it goes through PuTTY and hung with OS Login.

**Other causes of 4003:** the `allow-iap-lab` rule is missing, you lack `roles/iap.tunnelResourceAccessor`, the zone is wrong, or the Grafana container isn't running.

After the fix, Grafana loads through the tunnel and the four incident rules show as **Provisioned**:

## Tested and not tested

- **Tested on a real VM:** setup, both incidents (`INC-A` and `INC-B` triggered and cleared via `deploy/gcp-vm/vm-incident.sh` over IAP SSH, verified `health=200`, `RestartCount=0`, `OOMKilled=false`, and `up{job="demo-app"} == 1`), a VM reset (Grafana comes back with its password), seeding both notebooks (HTTP 201, all four charts render), IAP access, and the four alert rules loading as **Provisioned** in Grafana 13.3.0 (see Troubleshooting).
- **Tested statically (`scripts/check-repo.sh`):** shell syntax, JSON/YAML, Markdown links, banned terms, no project IDs or secrets.
- **Not tested:** a second setup from a clean project; the `repo-checks` workflow on GitHub; the Notebooks export script against the live API; the alert rules actually firing during INC-A and INC-B.
- **Known limits:** one VM in one zone, no high availability. The Notebooks API is public preview (v2beta1) and may change.

## Repository layout

```text
README.md  PROJECT_SPEC.md  CLAUDE.md
.github/        copilot-instructions.md, dependabot.yml, workflows/repo-checks.yml
demo-app/       app.py (server and loadgen), Dockerfile, README.md
deploy/gcp-vm/  setup-vm.sh, startup.sh, vm-incident.sh, remediate.sh, seed-notebooks.sh, teardown-vm.sh
                Dockerfile.grafana, Dockerfile.prometheus
                grafana/ (grafana.ini, provisioning incl. alerting/, dashboards)
                prometheus/ (prometheus.yml, rules.yml)
                notebooks/ (inc-a-memory-leak.json, inc-b-errors-latency.json)
docs/           gcp-vm-lab.md, grafana-recovery-runbook.md, notebook-postmortem-template.md,
                verification-checklist.md, screenshot-session.md, worked-example-*.md,
                adr/ (0001, 0002, 0004), images/ ( 7 screenshots), notebooks/exports/, postmortems/
scripts/        export-notebooks.sh, check-repo.sh
```

## Rules for contributors and AI assistants

Read [PROJECT_SPEC.md](PROJECT_SPEC.md) first. Use `<PROJECT_ID>` and `<PROJECT_NUMBER>` placeholders, never commit secrets or database files, and run `scripts/check-repo.sh` before every PR.

## Automated triage and approval

See [docs/incident-response-flow.md](docs/incident-response-flow.md) for the Grafana alerting rules (`deploy/gcp-vm/grafana/provisioning/alerting/`), idempotent remediation script (`deploy/gcp-vm/remediate.sh`), and approval-gated workflow (`.github/workflows/incident-remediation.yml`).

![Automated incident triage and approval workflow](docs/images/automated-triage-approval.jpeg)
*End-to-end lifecycle from alert trigger and Notebook investigation to automated triage and human approval.*


## Post-Remediation Evidence (`lab-vm`)

Both incidents were remediated on `lab-vm` via `./deploy/gcp-vm/remediate.sh --incident <A|B> --yes` (triage bundle saved under `/tmp/incident-triage-*.txt`, `demo-app` reset to `FAULT_MODE=none`, `/health` HTTP `200`, and Prometheus `up == 1`). Grafana UI captures were taken over an IAP tunnel (`http://localhost:3000`) to avoid Cloud Shell Web Preview `origin not allowed` rejections.

- **Alert Rules (Main Folder):** ![Alert rules resolved](docs/images/alert-rules-resolved.png) — all 4 `incident-lab` rules normal on a `10s` interval.
- **INC-A Rule Detail:** ![INC-A memory near limit rule detail](docs/images/inc-a-alert-rule-normal.png) — `- **INC-A Rule Detail:** ![INC-A memory near limit rule detail](docs/images/inc-a-alert-rule-normal.png) — Normal state after remediation, resident memory flat at about 23 MB.
- **INC-A Notebook:** ![INC-A notebook solved](docs/images/inc-a-notebook-solved.png) — resident memory below `128 MiB` with `0` restarts (header still shows earlier `2026-12-19` drill window).
- **INC-B Notebook:** ![INC-B notebook solved](docs/images/inc-b-notebook-solved.png) — p95 latency around `48-49 ms` with `0%` 5xx ratio (header still shows earlier `2026-12-20` drill window).
