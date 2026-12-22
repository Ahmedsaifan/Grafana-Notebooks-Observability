# demo-app

A dependency-free Python service for the incident lab. It exposes Prometheus metrics and can be started in two failure modes. A second mode of the same image, `loadgen`, sends steady traffic so the metrics always have data.

## Endpoints (port 8080)

| Path | Purpose |
|---|---|
| `/`, `/work` | Simulated work (5-50 ms healthy). Faults apply here |
| `/healthz`, `/health` | Probe endpoints, not counted in metrics. Kubernetes uses `/healthz`. Cloud Run reserves paths ending in `z`, so use `/health` there |
| `/metrics` | Prometheus exposition |

## Metrics

| Metric | Type | Notes |
|---|---|---|
| `http_requests_total{method,path,status}` | counter | 5xx errors are the `status=~"5.."` series |
| `http_request_duration_seconds_bucket{path,le}` | histogram | buckets 5 ms to 10 s |
| `process_resident_memory_bytes` | gauge | process RSS |
| `demo_app_memory_limit_bytes` | gauge | cgroup limit (128Mi in the manifest) |
| `demo_app_fault_active{mode}` | gauge | which fault the process started with |
| `process_start_time_seconds` | gauge | changes on every restart |

## Fault scenarios

Faults are chosen at process start through environment variables, so they survive restarts. `scripts/trigger-incident.sh` flips them with `kubectl set env`.

| Scenario | `FAULT_MODE` | Behaviour | Expected symptoms |
|---|---|---|---|
| A | `memory_leak` | Holds `LEAK_MB_PER_SEC` (2) more MiB every second | RSS climbs to the 128Mi limit in about a minute, `OOMKilled`, then `CrashLoopBackOff`; scrape target `up` drops to 0 |
| B | `errors_latency` | Adds about `LATENCY_MS` (800 +/- 300) and returns 500 for `ERROR_RATE` (0.4) of requests | 5xx ratio near 40%, p95 latency above 1 s, memory flat |

## Build and push (from a machine with internet)

The cluster has no egress, so the image must be in private ECR.

```bash
ACCOUNT_ID=123456789012; REGION=ap-southeast-1
REPO=$ACCOUNT_ID.dkr.ecr.$REGION.amazonaws.com/demo-app

aws ecr create-repository --repository-name demo-app --region $REGION \
  --image-scanning-configuration scanOnPush=true --encryption-configuration encryptionType=KMS
aws ecr get-login-password --region $REGION | docker login --username AWS --password-stdin ${REPO%/*}

# Match your node architecture (arm64 for Graviton, amd64 otherwise)
docker build --platform linux/amd64 -t $REPO:0.1.0 demo-app/
docker push $REPO:0.1.0
```

Then set `newName` in `demo-app/k8s/kustomization.yaml` and deploy:

```bash
kubectl apply -k manifests/      # monitoring stack (creates the monitoring namespace)
kubectl apply -k demo-app/k8s    # workloads namespace, demo-app, loadgen
```

## Run locally

```bash
python3 demo-app/app.py serve                       # healthy
FAULT_MODE=errors_latency python3 demo-app/app.py serve
curl -s localhost:8080/metrics
```
