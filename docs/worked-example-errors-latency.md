# Worked example B: HTTP 500 spike and latency

A real run of this lab, investigated in a Grafana 13.3 Notebook on the e2-micro VM. **Controlled lab exercise, not production data.** The numbers are real Prometheus measurements from that run.

**Run date:** 2026-12-20 **Environment:** GCP e2-micro VM **Grafana:** 13.3.0 **Notebook:** `INC-B error spike and latency`

## 1. Question
Why did users get errors and slow responses between 10:46 and 10:57 UTC on 2026-12-20?

## 2. Absolute UTC window
`2026-12-20 10:46:24Z` to about `10:56:33Z`, printed by `deploy/gcp-vm/vm-incident.sh B`. The notebook range was 10:40 to 11:05 UTC, so recovery is visible too.

## 3. PromQL evidence

| Chart | Query | What it showed |
|---|---|---|
| p95 latency | `histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket{job="demo-app"}[1m])))` | About 0.05 s before, about 2.2 s from 10:47 to 10:57, then back to about 0.05 s |
| 5xx ratio | `(sum(rate(http_requests_total{job="demo-app",status=~"5.."}[1m])) or vector(0)) / sum(rate(http_requests_total{job="demo-app"}[1m]))` | 0 before, about 0.3 to 0.5 from 10:47, 0 again after 10:57 |

`or vector(0)` makes the ratio show 0 after the errors stop. Without it the line simply ends, because no 5xx series exists to divide.

## 4. Root cause
The fault was injected on purpose (`FAULT_MODE=errors_latency`). About 40% of requests returned HTTP 500 and the others took longer. Memory stayed flat, which rules out the memory leak from example A.

## 5. Mitigation
`demo-app` was restarted with `FAULT_MODE=none` at about 10:56:33Z. The error ratio dropped to 0 and p95 latency returned to about 0.05 s.

## 6. Action items
- Alert when the 5xx ratio is above 5% for 5 minutes.
- Alert when p95 latency is above 500 ms for 5 minutes.
- Add an availability SLO.
