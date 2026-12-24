# Incident response flow

The order is fixed: **alerts trigger first, then a Notebook investigates the root cause.** An alert tells you something is wrong and where to look. The Notebook is where you prove why. Remediation comes last, and only after triage.

Target architecture: the single GCP VM `lab-vm` (`e2-micro`, `us-central1-a`, 1 GB RAM) running Docker containers `grafana`, `prometheus`, `demo-app` and `loadgen`, reached only through IAP. Only `<PROJECT_ID>` and `<PROJECT_NUMBER>` placeholders appear in this repository.

## Status

| Part | Status |
|---|---|
| Alert rules load as **Provisioned** in Grafana 13.3.0 | Tested on the live VM (screenshot) |
| `remediate.sh` logic (flags, prompts, exit codes, `--dry-run`) | Tested against stand-ins for `gcloud`, `docker` and `curl`, not on the live VM |
| INC-A and INC-B fault injection + clear via `vm-incident.sh` (`health=200`, `up == 1`; `/api/v1/alerts` empty at snapshot) | Tested on live VM (alerts firing not captured) |
| GitHub Actions remediation (authentication, IAP SSH, approval gate, report artifact) | **Not tested** |
| `remediate.sh` over real IAP SSH on `lab-vm` | **Not tested** |

## Incidents covered

- **INC-A (`memory_leak`):** memory approaching the 128 MiB limit, or the process restarting (OOM kill).
- **INC-B (`errors_latency`):** a high HTTP `5xx` ratio, or high `p95` latency.

## The four alert rules

Grafana loads them at start-up from `deploy/gcp-vm/grafana/provisioning/alerting/`. Find them in Grafana under **Alerting → Alert rules → Grafana-managed → Incident lab → incident-lab**. They are evaluated every 10 seconds and show as **Provisioned** (read-only in the UI).

| Rule | Incident | Fires when | Expression | For |
|---|---|---|---|---|
| `INC-A memory near limit` | INC-A | memory above 110 MiB (limit 128 MiB) | `max_over_time(process_resident_memory_bytes{job="demo-app"}[2m])` > 115343360 | 0s |
| `INC-A demo-app restarted` | INC-A | the process restarted in the last 5 minutes | `changes(process_start_time_seconds{job="demo-app"}[5m])` > 0 | 0s |
| `INC-B 5xx ratio above 10%` | INC-B | more than 10% of requests return 5xx | `(sum(rate(http_requests_total{job="demo-app",status=~"5.."}[1m])) or vector(0)) / sum(rate(http_requests_total{job="demo-app"}[1m]))` > 0.10 | 30s |
| `INC-B p95 latency above 1s` | INC-B | p95 latency above 1 second | `histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket{job="demo-app"}[1m])))` > 1.0 | 30s |

Each rule is labelled `incident` (INC-A or INC-B), `severity` and `service=demo-app`. A rule goes Normal → Pending → Firing.

The contact point is a placeholder that delivers nowhere, because the lab keeps no secrets in Git. The alert **state** is still visible in the Grafana UI, and Grafana logs a failed delivery to the placeholder. **Grafana does not call GitHub**, so nothing starts the remediation workflow automatically: a person starts it after an alert fires.

## Flow

1. **Alert fires.** Open **Alerting → Alert rules**. The rule name tells you the incident and the signal. Note the time it started firing.
2. **Triage.** Open **Dashboards → Incident overview (demo-app)**. Check which signal moved: memory and restarts point to INC-A, error ratio and latency point to INC-B. For saved evidence, run `deploy/gcp-vm/remediate.sh --incident A|B --triage-only` (read-only) or start the workflow below.
3. **Investigate in a Notebook.** Create or seed an incident Notebook. Set the absolute UTC window from the alert's start time, with 5 minutes of padding before and 10 after. Add PromQL cells using the same expressions as the rules, then write the root cause. Both INC-A rules firing together means a memory leak ending in an OOM restart. Both INC-B rules firing means errors and latency together. One rule alone is a lead, not a conclusion.
4. **Mitigate.** In the lab, return `demo-app` to healthy with `deploy/gcp-vm/vm-incident.sh none`, with `remediate.sh` (next section), or through the approval-gated workflow.
5. **Verify.** The rules return to Normal, `/health` returns 200, and the Prometheus targets are up. The charts should return to baseline within a few minutes.
6. **Silences (planned drills).** When you start an incident on purpose with `vm-incident.sh`, create a silence under **Alerting → Silences** with the matcher `incident = INC-A` (or `INC-B`) and expire it when the drill ends. A silence mutes notifications only. The rules still evaluate and still show Firing.
7. **Post-incident notes.** Finish the Notebook with root cause, mitigation and action items ([template](notebook-postmortem-template.md)). Record the UTC window, the rules that fired, and the gap between the incident start and the alert firing. Export before Prometheus's 24 hours run out: `scripts/export-notebooks.sh`.

## Remediation script

`deploy/gcp-vm/remediate.sh --incident A|B [--triage-only] [--dry-run] [--yes] [--timeout SECS]` runs from a machine that has `gcloud` (Cloud Shell, Git Bash). It reaches the VM over IAP SSH itself, as `vm-incident.sh` does.

- **Triage (always, read-only):** `docker ps`, `docker stats --no-stream`, `demo-app` restart count and OOM status, the last 50 log lines of `demo-app`, `prometheus` and `loadgen`, and Prometheus snapshots. The report is saved to `/tmp/incident-triage-<A|B>-<UTC time>.txt` on the machine running the script (mode 0600).
- **Remediation (not with `--triage-only` or `--dry-run`):** resets `demo-app` with `vm-incident.sh none` (skipped if it already runs with `FAULT_MODE=none`), waits up to the timeout for `/health` = 200, then for `count(up{job=~"demo-app|prometheus"} == 1) == 2`. It asks before resetting unless `--yes` is given, and refuses to run without a terminal and without `--yes`.
- **Exit codes:** 0 verified healthy (or triage done), 1 failure or not healthy, 2 bad usage.
- `--dry-run` prints the plan and contacts nothing.

## Approval-gated workflow (`workflow_dispatch`)

`.github/workflows/incident-remediation.yml` runs **only when a person starts it**: **Actions → Incident Remediation → Run workflow**, choosing the incident `A` or `B`. It has two jobs:

1. **`auto-triage` (read-only):** authenticates to Google Cloud, reaches `lab-vm` over IAP SSH, runs triage with `--triage-only`, and uploads the report as a workflow artifact.
2. **`remediate` (approval required):** `needs: auto-triage` and uses the GitHub **environment** `lab-vm-production`. The job waits until a required reviewer approves it, then runs the remediation with `--yes`.

**Status: Not tested.** It has not run on GitHub and has not touched the VM.

Setup, done in the GitHub web UI (never in the repository):
- Environment `lab-vm-production` with **required reviewers**.
- Repository secrets named `GCP_WORKLOAD_IDENTITY_PROVIDER`, `GCP_IAP_DEPLOY_SA` and `GCP_PROJECT_ID`. Do not write their values in any file, issue or chat.
- Authentication is keyless (WIF, OIDC federation from GitHub Actions to Google Cloud): no key file is created or stored. Access to the VM is over IAP SSH only. Do not widen IAM or the firewall for this workflow, and give the deploy service account only the minimum roles for IAP tunnelling and SSH to `lab-vm`. The exact roles are **unverified**: confirm them against Google's IAP and OS Login documentation before granting anything.
- Commands you run by hand use `--project=<PROJECT_ID>`.

### Known issues to fix before the first run

Found by reading the workflow; none has been exercised.
- The `remediate` job's "Set up Cloud SDK" step names an action that does not exist (`actions/setup-gcloud@v2`). The `auto-triage` job uses the correct `google-github-actions/setup-gcloud@v2`.
- Both SSH steps pipe `remediate.sh` to the VM and run it there (`bash -s -- ...`), but the script is written to run on a machine with `gcloud` and starts the SSH itself. On the VM it would stop with "No project set". The jobs should run `deploy/gcp-vm/remediate.sh --incident "$INCIDENT" ...` on the runner after authenticating, with `PROJECT_ID` set from the `GCP_PROJECT_ID` secret.

## Local verification commands

- Dry run: `deploy/gcp-vm/remediate.sh --incident A --dry-run`
- Triage only (needs the VM running): `deploy/gcp-vm/remediate.sh --incident B --triage-only`
- Audit: `scripts/check-repo.sh`
