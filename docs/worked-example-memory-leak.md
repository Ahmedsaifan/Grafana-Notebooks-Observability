# Worked example A: memory leak

A real run of this lab, investigated in a Grafana 13.3 Notebook on the e2-micro VM. The traffic comes from this repo's own `loadgen`, so this is a **controlled lab exercise, not production data**. The numbers below are real Prometheus measurements from that run.

**Run date:** 2026-12-19 **Environment:** GCP e2-micro VM (`docs/gcp-vm-lab.md`) **Grafana:** 13.3.0
**Notebook:** `INC-A memory leak` **Screenshots:** `docs/images/` (see [screenshot-session.md](screenshot-session.md))

## 1. Question
Why did `demo-app` restart repeatedly between 19:24 and 19:35 UTC on 2026-12-19?

## 2. Absolute UTC window
`2026-12-19 19:24:28Z` to `19:34:37Z`, printed by `deploy/gcp-vm/vm-incident.sh A`. The notebook time range was set to 19:10 to 19:40 UTC to show the healthy period before and after.

## 3. PromQL evidence

| Cell | Query | What it showed |
|---|---|---|
| Memory | `process_resident_memory_bytes{job="demo-app"}` | About 25 MB while healthy, then a repeating sawtooth: climbs to roughly 130 to 140 MB, then drops back |
| Limit | `demo_app_memory_limit_bytes{job="demo-app"}` | A flat line at 128 MiB (about 134 MB), the container limit |
| Restarts | `changes(process_start_time_seconds{job="demo-app"}[5m])` | Above 0 only during the window (about ten sawtooth cycles) |

## 4. Root cause
The fault was injected on purpose (`FAULT_MODE=memory_leak`). Memory grew about 2 MiB per second until it reached the 128 MiB limit, the container was OOM-killed and restarted, and this repeated for about ten minutes.

## 5. Mitigation
`demo-app` was restarted with `FAULT_MODE=none` at 19:34:37Z. Memory returned to about 25 MB and stayed flat.

## 6. Action items
- Alert when memory is above 90% of the limit for 2 minutes.
- Alert on more than 2 restarts in 10 minutes.
- Fix the allocation path that holds memory.

**Not verified:** the exact restart count (read it from the restarts panel), and whether the notebook export works against a real Grafana (`scripts/export-notebooks.sh` was tested only against a stub server).
