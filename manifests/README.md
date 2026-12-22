# Kubernetes manifests

Kustomize layout. Build everything with `kubectl kustomize manifests/` or apply with `kubectl apply -k manifests/`.

| Path | Contents |
|---|---|
| `base/` | `monitoring` namespace (Pod Security `restricted`), encrypted `gp3-kms` StorageClass |
| `monitoring/prometheus/` | Prometheus StatefulSet, config, rules, Services, PVC template |
| `monitoring/kube-state-metrics/` | kube-state-metrics Deployment with least-privilege RBAC |
| `grafana/` | Grafana 13.3.0 Deployment, `grafana.ini`, datasource provisioning, PVC |
| `networkpolicies/` | Default deny plus explicit allow rules for the `monitoring` namespace. The `workloads` namespace has its own policies in `demo-app/k8s/` |

## Before you apply

1. **Replace placeholders** (marked `REPLACE`):
   - `base/storageclass.yaml`: `kmsKeyId` (your CMK ARN)
   - `networkpolicies/kube-state-metrics.yaml`: the CIDR that holds the EKS control-plane ENIs
2. **Mirror images** into private ECR (the cluster has no internet) and enable the `images:` block in `kustomization.yaml`. Verify each pinned tag exists, then pin by digest.
3. **Create the Grafana credentials Secret** out-of-band. It is deliberately not in Git:

   ```bash
   kubectl apply -k manifests/    # creates the namespace; Grafana waits for the Secret
   kubectl -n monitoring create secret generic grafana-admin-credentials \
     --from-literal=admin-user=admin \
     --from-literal=admin-password="$(openssl rand -base64 24)" \
     --from-literal=secret-key="$(openssl rand -hex 32)"
   ```

   Until the Secret exists the Grafana pod stays in `ContainerCreating`. Read the password back with
   `kubectl -n monitoring get secret grafana-admin-credentials -o jsonpath='{.data.admin-password}' | base64 -d`.

## Access (no load balancers)

```bash
kubectl -n monitoring port-forward svc/grafana 3000:3000
# then browse http://localhost:3000 in Chrome or Firefox
```

Secure cookies (`cookie_secure = true`) are accepted on `http://localhost` by Chrome and Firefox, but Safari will not keep the session.
When the cluster API is only reachable from inside the VPC, run the port-forward on an SSM-managed host and tunnel the port with `aws ssm start-session` (see `terraform-notes/aws-hardening.md`).

## Retention demo

Retention is controlled by `PROM_RETENTION` and `PROM_RETENTION_SIZE` in `monitoring/prometheus/kustomization.yaml` (default `24h` / `4GB`).
Changing either regenerates the ConfigMap and rolls the StatefulSet. Keep the size cap below the 5Gi PVC.

## Design notes

- **Static scrape targets.** Prometheus uses DNS names, not Kubernetes service discovery, so its ServiceAccount token is not mounted and it needs no RBAC.
- **node-exporter is not included.** It requires `hostNetwork`, `hostPID` and `hostPath` volumes, all forbidden by the `restricted` Pod Security level. Running it would need a separate namespace at `privileged`, which weakens the posture; node metrics are a deliberate gap.
- **kube-state-metrics is the only workload with API access**, restricted to read-only `list`/`watch` on the resources it exports.
- **`kubectl port-forward` is not filtered by NetworkPolicy.** It reaches the pod through the kubelet, so no ingress rule exists for it. Access is controlled by Kubernetes RBAC (`pods/portforward`) instead.
- **Single replica, SQLite on EBS.** Simple and cheap for a demo, not highly available.
