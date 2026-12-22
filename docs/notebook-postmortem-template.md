# Notebook postmortem template

A walkthrough for the on-call engineer. You build the investigation **live in a Grafana 13.3 Notebook**, in this order:

1. Incident Question
2. Absolute UTC Time Window
3. PromQL Evidence
4. Root Cause
5. Mitigation
6. Action Items

The Notebook keeps the question, the evidence and the reasoning in one place. When you finish, export it and commit the result under `docs/postmortems/` (see [Hand-off and export](#hand-off-and-export)).

**Before you start**

- Notebooks are a public-preview feature: `dashboard.notebooks` must be on (it is, in `manifests/grafana/grafana.ini`).
- You need the Editor or Admin role to create and edit notebooks. Viewers can only read them.
- Reach Grafana with `./scripts/port-forward.sh` (add the SSM hops if the cluster API is private).
- Have the incident start/end timestamps ready. In the lab, `scripts/trigger-incident.sh` prints them.

> Facts about Notebooks used here come from the Grafana 13.3 Notebooks documentation. Where the docs are silent, [verification-checklist.md](verification-checklist.md) says what to test.

---

## Notebook header (first text cell)

Copy this into the first text cell and fill it in.

```markdown
# <Short incident title>

| Field | Value |
|---|---|
| Incident ID | INC-YYYYMMDD-NN |
| Severity | SEV1 / SEV2 / SEV3 |
| Status | Investigating / Mitigated / Resolved |
| On-call | <name> |
| Notebook created (UTC) | YYYY-MM-DDTHH:MM:SSZ |
| Data source | Prometheus (retention: 24h, see Step 2) |
```

---

## Step 1: Incident Question

**Goal:** one sentence you can prove or disprove with data. Write it before you run any query, so the evidence answers a question instead of going looking for one.

**Rules**

- One question, falsifiable, naming the symptom and the service.
- State the expected answer type: a cause, a scope, or a comparison.
- If the question changes during the investigation, do not overwrite it: add `Revised question (HH:MM UTC):` below the original.

**Template (text cell)**

```markdown
## 1. Incident question

**Question:** Why did <symptom> on <service> between <start> and <end> (UTC)?

**Who noticed / how:** <alert name, user report, dashboard>
**Initial hypotheses (ranked):**
1. <hypothesis A>
2. <hypothesis B>
```

**Lab examples**

| Scenario | Question |
|---|---|
| A | Why did `demo-app` stop answering scrapes and keep restarting between `<start>` and `<end>`? |
| B | Why did the `demo-app` 5xx ratio and p95 latency rise between `<start>` and `<end>`? |

---

## Step 2: Absolute UTC Time Window

**Goal:** pin the investigation to a fixed window so everyone, now and in a month, looks at the same minutes.

**How**

1. Take the incident start and end from the alert, or from `trigger-incident.sh` output.
2. Add padding: **5 minutes before** the start (the baseline) and **10 minutes after** the end (recovery). `trigger-incident.sh` prints this range for you.
3. Set the Notebook toolbar time range to those **absolute** timestamps. Relative ranges such as "Last 30 minutes" keep moving and will show different data tomorrow.
4. For each evidence panel, **lock** its time range so a later edit of the toolbar cannot change what the panel shows. The locked range is displayed above the panel.
5. Record the window in a text cell, in ISO-8601 UTC.

**Template (text cell)**

```markdown
## 2. Time window (UTC)

| | Timestamp |
|---|---|
| Baseline starts | YYYY-MM-DDTHH:MM:SSZ |
| Incident starts | YYYY-MM-DDTHH:MM:SSZ |
| Incident ends / mitigated | YYYY-MM-DDTHH:MM:SSZ |
| Recovery check ends | YYYY-MM-DDTHH:MM:SSZ |

Prometheus retention: 24h. Evidence expires from Prometheus around <start + 24h>.
```

> **Warning: a locked time range is not a snapshot.** Locking keeps the *window* fixed; it does not save the query *results*. Once Prometheus drops that data (retention is 24h by default, see `PROM_RETENTION`), the panels go empty even though the locked range is still displayed. Capture evidence before it expires (see Step 3, "Preserve the evidence").

---

## Step 3: PromQL Evidence

**Goal:** every claim in your root cause points to a query result.

**Pattern: one evidence block per claim**

Each block is three things, in this order:

1. A **panel** with the PromQL query (add it from Explore or a dashboard; note that panels added this way are copies, so later changes to the source do not update the Notebook).
2. A **"What it shows"** text cell: the observation, in plain words, with numbers.
3. A **"So what"** text cell: what it means for the hypotheses.

**Minimum evidence set**

| Kind | Question it answers |
|---|---|
| Symptom | Is the problem real, and how big? |
| Scope | Which service, path or pod? Everything or a slice? |
| Cause candidate | What changed or saturated at the start time? |
| Counter-evidence | What did you check and rule out? (Equally important.) |

**Template (text cell, repeat per block)**

```markdown
### E1: <short title>
**Query:** `<PromQL, pasted verbatim, with explicit job/namespace labels>`
**What it shows:** <observation with numbers and UTC times>
**So what:** <supports / weakens which hypothesis>
```

**Lab query sets** (the same ones `trigger-incident.sh` prints)

Scenario A: memory leak, OOMKilled, CrashLoopBackOff

```promql
process_resident_memory_bytes{job="demo-app"}
process_resident_memory_bytes{job="demo-app"} / demo_app_memory_limit_bytes{job="demo-app"}
kube_pod_container_status_restarts_total{namespace="workloads",container="demo-app"}
kube_pod_container_status_last_terminated_reason{namespace="workloads",container="demo-app",reason="OOMKilled"}
kube_pod_container_status_waiting_reason{namespace="workloads",container="demo-app",reason="CrashLoopBackOff"}
up{job="demo-app"}
changes(process_start_time_seconds{job="demo-app"}[10m])
```

Scenario B: 5xx spike and latency

```promql
sum(rate(http_requests_total{job="demo-app"}[1m]))
sum(rate(http_requests_total{job="demo-app",status=~"5.."}[1m]))
sum(rate(http_requests_total{job="demo-app",status=~"5.."}[1m])) / sum(rate(http_requests_total{job="demo-app"}[1m]))
histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket{job="demo-app"}[1m])))
histogram_quantile(0.50, sum by (le) (rate(http_request_duration_seconds_bucket{job="demo-app"}[1m])))
process_resident_memory_bytes{job="demo-app"}
demo_app_fault_active{job="demo-app"} == 1
```

**Preserve the evidence (do this before the retention window closes)**

- Take a **screenshot of each key panel** and save it to `docs/postmortems/assets/<incident-id>/`. A Markdown export contains JSON query definitions, not rendered charts, so screenshots are the only visual record that survives (a PDF export would keep the charts, but needs an image renderer, which this stack does not include).
- Copy the key numbers (peak, time of peak, ratio, duration) into the "What it shows" cells as text. Text cells are stored with the Notebook; query results are not.

---

## Step 4: Root Cause

**Goal:** a causal statement backed by evidence IDs, with a stated confidence.

**Template (text cell)**

```markdown
## 4. Root cause

**Trigger:** <the change or event that started it, with UTC time> (E_)
**Root cause:** <the underlying defect or condition> (E_, E_)
**Contributing factors:**
- <factor> (E_)
**Why it was not caught earlier (detection gap):** <missing alert / wrong threshold / no test>
**Confidence:** High / Medium / Low, because <reason>
**What would disprove this:** <observation that would change the conclusion>
**Ruled out:** <hypothesis> because <evidence E_>
```

**Lab examples**

| Scenario | Root cause sentence |
|---|---|
| A | The service allocated memory without releasing it at about 2 MiB/s, reached the 128Mi container limit within a minute of each start, was OOMKilled and restarted until back-off began (E1 to E5). Memory was flat before the start time (E1). |
| B | From the start time, requests were delayed by roughly 0.8 s and about 40% returned HTTP 500 (E2, E3, E4). Memory was flat, which rules out resource exhaustion (E7). The fault marker shows the service was started in the `errors_latency` mode (E8). |

---

## Step 5: Mitigation

**Goal:** record what stopped the damage, when, and prove it worked.

**Template (text cell)**

```markdown
## 5. Mitigation

| Time (UTC) | Action | By |
|---|---|---|
| HH:MM | <first mitigation attempt> | <name> |
| HH:MM | <the action that worked> | <name> |

**Time to detect:** <incident start to first alert/notice>
**Time to mitigate:** <incident start to mitigation>
**Rollback / undo command:** `<exact command>`
**Recovery proof:** `<PromQL>`, showing <metric back to baseline> from HH:MM UTC (E_)
```

**Lab:** the mitigation is setting `FAULT_MODE=none` (`kubectl -n workloads set env deployment/demo-app FAULT_MODE=none`), which `trigger-incident.sh` runs at the end of the window. The recovery proof is the same query as the symptom, showing a return to baseline.

---

## Step 6: Action Items

**Goal:** changes that make this incident less likely, faster to detect, or cheaper to fix. Include at least one "prevent" and one "detect".

**Template (text cell)**

```markdown
## 6. Action items

| ID | Action | Type | Owner | Priority | Due | Link |
|---|---|---|---|---|---|---|
| AI-1 | <specific, verifiable action> | Prevent / Detect / Mitigate / Process | <name> | P1 / P2 / P3 | YYYY-MM-DD | <issue URL> |
```

**Lab examples**

| Scenario | Examples |
|---|---|
| A | Detect: alert when memory exceeds 80% of the limit for 2 minutes. Detect: alert on `kube_pod_container_status_restarts_total` increasing. Prevent: fix the allocation that is never released; add a load test that watches memory. |
| B | Detect: alert on 5xx ratio above 5% for 5 minutes. Detect: alert on p95 latency above the objective. Prevent: add a timeout and circuit breaker around the slow dependency. |

---

## Hand-off and export

Complete this list before you close the Notebook, hand it to the next shift, or run `scripts/cleanup.sh`. Notebooks are stored in Grafana's database on the PersistentVolume, so tearing down the namespace destroys them.

- [ ] Notebook status shows **Saved** (not "Unsaved changes" or "Save failed").
- [ ] Screenshots of key panels saved in `docs/postmortems/assets/<incident-id>/`.
- [ ] Markdown exported and saved as `docs/postmortems/YYYY-MM-DD-<slug>.md`. (Panels appear in it as JSON code blocks, not charts.)
- [ ] `./scripts/export-notebooks.sh` run, and the JSON committed under `docs/notebooks/exports/`.
- [ ] Action items copied into your tracker.
- [ ] Next on-call told the Notebook name and the current status in your hand-off channel. Do not rely on a second person editing the same Notebook at the same time (see checklist test T4).

---

## Appendix: Markdown skeleton for `docs/postmortems/`

```markdown
# <Incident title> (INC-YYYYMMDD-NN)

Status: Resolved | Severity: SEVn | Window (UTC): <start> to <end>

## 1. Incident question
## 2. Time window (UTC)
## 3. Evidence
(E1..En: query, what it shows, so what. Screenshots in assets/<incident-id>/)
## 4. Root cause
## 5. Mitigation
## 6. Action items
```
