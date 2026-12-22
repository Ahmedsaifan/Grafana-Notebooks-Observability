# ADR 0001: Static scrape targets, no node-exporter

**Status:** accepted

**Context.** The `monitoring` namespace enforces Pod Security `restricted`. Prometheus can discover targets through the Kubernetes API (needs a mounted service-account token and RBAC) or from fixed DNS names. node-exporter needs `hostNetwork`, `hostPID` and `hostPath` volumes, all forbidden by `restricted`.

**Decision.** Prometheus scrapes fixed DNS names (`demo-app`, `kube-state-metrics`, itself). Its ServiceAccount token is not mounted and it has no RBAC. node-exporter is not deployed.

**Consequences.**
- Smaller attack surface: only kube-state-metrics talks to the Kubernetes API, with read-only `list`/`watch`.
- Adding a target means editing `prometheus.yml` (the pod restarts on change).
- No node-level metrics (CPU, disk, network of nodes). If they are needed, run node-exporter in a separate namespace at `privileged`, or use the cloud provider's node metrics.
