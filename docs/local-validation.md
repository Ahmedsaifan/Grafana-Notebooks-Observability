# Validate locally on single-node K3s (k3d), then clean up

Goal: prove the manifests, the demo app and the scripts work on a throwaway laptop cluster, run the incident scenarios, then delete everything. Costs nothing. About 20 minutes.

This validates the Kubernetes layer. It does **not** validate AWS-specific parts (EBS CSI and KMS, VPC endpoints, SSM, IRSA); those need the EKS path in `manifests/README.md` and `terraform-notes/aws-hardening.md`.

## Prerequisites (Windows 10 + Git Bash)

- Docker Desktop (WSL2 backend) running, with about 4 GB of memory available to it.
- `kubectl` and `k3d` v5 (install with winget, Chocolatey or Scoop).
- Git for Windows (Git Bash).

In every Git Bash session:

```bash
export MSYS_NO_PATHCONV=1      # stop Git Bash rewriting paths and resource names
```

Line endings: `.gitattributes` forces LF for scripts. If a script fails with `\r: command not found`, you cloned with CRLF; run `git config core.autocrlf input`, re-clone, and try again.

On Linux or WSL2 you can use plain K3s instead of k3d (`curl -sfL https://get.k3s.io | sh -s - --disable traefik --disable servicelb`); the overlays are the same.

## 1. Create the cluster

```bash
k3d cluster create evidence-lab --servers 1 --agents 0 \
  --k3s-arg "--disable=traefik@server:0" --k3s-arg "--disable=servicelb@server:0"
kubectl config current-context        # expect k3d-evidence-lab
```

K3s enforces NetworkPolicies out of the box, so the default-deny rules are really tested.

## 2. Build and import the demo app

```bash
docker build -t demo-app:0.1.0 demo-app
k3d image import demo-app:0.1.0 -c evidence-lab
```

## 3. (Optional) shorten Prometheus retention to test the time-lock caveat

In `manifests/monitoring/prometheus/kustomization.yaml` set `PROM_RETENTION=2h` before applying. See test T1 in `docs/verification-checklist.md`.

## 4. Deploy

```bash
kubectl apply -k manifests/overlays/local-k3d
kubectl -n monitoring create secret generic grafana-admin-credentials \
  --from-literal=admin-user=admin \
  --from-literal=admin-password="$(openssl rand -base64 24)" \
  --from-literal=secret-key="$(openssl rand -hex 32)"
kubectl apply -k demo-app/k8s/overlays/local-k3d
```

The overlays change only two things: the `gp3-kms` StorageClass uses K3s's built-in `local-path` provisioner, and kube-state-metrics may reach the K3s API server on port 6443.

## 5. Check that everything is up

```bash
kubectl -n monitoring get pods,pvc
kubectl -n workloads get pods
```

| Expect | If not |
|---|---|
| `prometheus-0`, `grafana-...`, `kube-state-metrics-...` Running; PVCs Bound | PVC Pending: `kubectl get sc` should show `gp3-kms` with provisioner `rancher.io/local-path` |
| `demo-app` and `loadgen` Running | `ErrImagePull`: repeat step 2 |
| Grafana stays `ContainerCreating` | the Secret from step 4 is missing |

Open Grafana: `./scripts/port-forward.sh`, then http://localhost:3000 in Chrome or Firefox. Log in with the user and password you put in the Secret:

```bash
kubectl -n monitoring get secret grafana-admin-credentials -o jsonpath='{.data.admin-password}' | base64 -d; echo
```

In Grafana, Explore, run `up`. Expect `demo-app`, `kube-state-metrics` and `prometheus` all at `1`. A target at `0` usually means a NetworkPolicy: `kubectl -n monitoring logs prometheus-0`.

## 6. Run the incident scenarios

```bash
./scripts/trigger-incident.sh B --duration 180 --save    # 5xx spike + latency
./scripts/trigger-incident.sh A --duration 300 --save    # memory leak -> OOMKilled -> CrashLoopBackOff
```

Each run prints the exact UTC window and the PromQL to paste into a Notebook, and reverts the fault at the end. Build the Notebook with `docs/notebook-postmortem-template.md`.

## 7. Run the verification checklist

Work through `docs/verification-checklist.md` (T1 to T4). Record results in that file.

## 8. Export, then clean up immediately

Notebooks live on the volume and die with it, so export first:

```bash
# Grafana: Administration > Users and access > Service accounts > create a Viewer, add a token
export GRAFANA_TOKEN=glsa_...            # keep it out of shell history and out of Git
./scripts/export-notebooks.sh            # writes docs/notebooks/exports/*.json
./scripts/cleanup.sh --local --yes
k3d cluster delete evidence-lab
```

Check the exports for credentials before `git add` (the script warns). Confirm nothing is left: `k3d cluster list` is empty and `docker ps` shows no `k3d-` containers.

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| kube-state-metrics crash-loops, logs show API timeouts | the 6443 egress rule is missing: you applied `manifests/` instead of `manifests/overlays/local-k3d` |
| Prometheus target for `demo-app` is down | the `workloads` namespace is not applied, or the image is missing |
| Safari keeps logging you out of Grafana | secure cookies are not kept over plain HTTP in Safari; use Chrome or Firefox |
| `port-forward.sh` says the port is in use | choose another: `--port 3001` |
