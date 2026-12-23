# demo-app

A dependency-free Python service for the incident lab. It exposes Prometheus metrics and can be started in two failure modes. A second mode of the same image, `loadgen`, sends steady traffic so the metrics always have data.

## Endpoints (port 8080)

| Path | Purpose |
|---|---|
| `/`, `/work` | Simulated work (5-50 ms healthy). Faults apply here |
| `/healthz`, `/health` | Health probes, not counted in metrics |
| `/metrics` | Prometheus exposition |

## Metrics

| Metric | Type | Notes |
|---|---|---|
| `http_requests_total{method,path,status}` | counter | 5xx errors are the `status=~"5.."` series |
| `http_request_duration_seconds_bucket{path,le}` | histogram | buckets 5 ms to 10 s |
| `process_resident_memory_bytes` | gauge | process RSS |
| `demo_app_memory_limit_bytes` | gauge | cgroup limit (128 MiB, set by `docker run --memory 128m` in `deploy/gcp-vm/startup.sh`) |
| `demo_app_fault_active{mode}` | gauge | which fault the process started with |
| `process_start_time_seconds` | gauge | changes on every restart |

## Fault scenarios

Faults are chosen at process start through environment variables, so they survive restarts. `deploy/gcp-vm/vm-incident.sh` recreates the container with the chosen mode and reverts it afterwards.

| Scenario | `FAULT_MODE` | Behaviour | Expected symptoms |
|---|---|---|---|
| A | `memory_leak` | Holds `LEAK_MB_PER_SEC` (2) more MiB every second | RSS climbs to the 128 MiB limit in about a minute, the container is OOM-killed and Docker restarts it (`--restart unless-stopped`); `up` drops to 0 briefly each time |
| B | `errors_latency` | Adds about `LATENCY_MS` (800 +/- 300) and returns 500 for `ERROR_RATE` (0.4) of requests | 5xx ratio near 40%, p95 latency above 1 s, memory flat |

## Build for the VM

The lab builds the image in Cloud Shell and streams it to the VM; there is no registry. `deploy/gcp-vm/setup-vm.sh` does it for you. By hand, from the repository root:

```bash
docker build -f demo-app/Dockerfile -t demo-app:lab demo-app
```

See [docs/gcp-vm-lab.md](../docs/gcp-vm-lab.md).

## Run locally

```bash
python3 demo-app/app.py serve                       # healthy
FAULT_MODE=errors_latency python3 demo-app/app.py serve
curl -s localhost:8080/metrics
```
