# Grafana Notebooks SRE Stack

A hardened, self-managed **Grafana OSS 13.3.0 + Prometheus** stack on Kubernetes in AWS, built for incident investigation with **Grafana Notebooks**.

- **Zero NAT Gateways.** Nodes live in private subnets and reach AWS only through VPC endpoints.
- **Zero AWS Load Balancers.** Nothing is exposed. No ALB, NLB or public ingress.
- **Access is strictly** AWS SSM Session Manager or `kubectl port-forward`.
- **Disposable by design.** One workflow tears everything down, so idle cost trends to zero.

> **Status:** Phase 1 (architecture and documentation). Kubernetes manifests, demo app and workflows are intentionally not written yet; see [Roadmap](#roadmap).

---

## Table of contents

1. [Problem statement](#1-problem-statement)
2. [Feature scope: OSS 13.3.0 vs Grafana Cloud](#2-feature-scope-self-managed-oss-1330-vs-grafana-cloud)
3. [High-Level Architecture (HLD)](#3-high-level-architecture-hld)
4. [Low-Level Architecture (LLD)](#4-low-level-architecture-lld)
5. [Incident → Notebook → Postmortem workflow](#5-incident--notebook--postmortem-workflow)
6. [Security design](#6-security-design)
7. [Cost-control design](#7-cost-control-design)
8. [Repository layout](#8-repository-layout)
9. [Roadmap](#9-roadmap)
10. [Known trade-offs](#10-known-trade-offs)

---

## 1. Problem statement

During an incident, the *evidence* and the *reasoning* usually live in different places:

| Artifact | Where it ends up |
|---|---|
| The question being asked ("why did p99 latency jump at 14:07?") | Slack thread or someone's head |
| PromQL queries and panels that answered it | Browser tabs, Explore history, screenshots |
| The reasoning that connected evidence to cause | A postmortem written days later from memory |

Each handoff loses context. The postmortem ends up as a reconstruction, not a record.

**Grafana 13.3 Notebooks** address this by keeping text cells, code cells and visualization panels in one shareable document. This project builds a realistic, locked-down platform around that idea:

1. Keep the **question**, the **PromQL evidence** and the **postmortem reasoning** in a single Notebook.
2. Run it on infrastructure that follows production-grade security and cost discipline.
3. Make the whole thing **reproducible** (GitOps) and **disposable** (teardown workflow).

The demo app emits controllable failure modes (latency injection, error bursts, saturation) so the investigation workflow can be exercised end to end.

---

## 2. Feature scope: self-managed OSS 13.3.0 vs Grafana Cloud

Grafana 13.3 ships several features that are **public preview and off by default** in self-managed installs. This repo enables exactly three toggles and does not depend on anything Cloud-only.

### Enabled in this stack (self-managed OSS 13.3.0)

| Feature toggle | What it gives us | Notes |
|---|---|---|
| `dashboard.notebooks` | Notebooks: text cells, code cells and visualization panels in one document | Public preview. With the toggle off, the Notebooks API returns 403. Notebooks cannot be stored in folders. Access is controlled by RBAC actions `notebooks:read`, `notebooks:create`, `notebooks:write`, `notebooks:delete`. |
| `grafana.dashboardGlobalVariables` | Cross-dashboard variables, managed under **Dashboards > Variables**, scoped globally or per folder | Public preview. Used to share `$service` / `$env` across the RED and USE dashboards. |
| `grafana.visualDesignRefresh` | First phase of the new UI | Reversible; the previous design can be switched back to at any time. |

Planned configuration (illustrative, will be generated in Phase 2):

```ini
[feature_toggles]
enable = dashboard.notebooks,grafana.dashboardGlobalVariables,grafana.visualDesignRefresh
```

### Not in scope (Grafana Cloud / Assistant-dependent)

| Capability | Why it is excluded |
|---|---|
| Gradual rollout of Notebooks | A Grafana Cloud delivery mechanism. Self-managed uses the explicit toggle instead. |
| Grafana Assistant (AI-built dashboards, dashboard plans, Undo turn, creating notebooks via Assistant) | Needs an LLM-backed service reachable from Grafana. This design has no NAT and no internet egress, so it is deliberately left out. Notebooks are authored manually. |

> Preview features can change between releases. The Notebooks API is currently `v2beta1`, so the export script in `scripts/` will pin to that version and fail loudly if it changes.

---

## 3. High-Level Architecture (HLD)

```mermaid
flowchart LR
    subgraph Operator["Operator workstation"]
        U["SRE / Engineer"]
    end

    subgraph AWS["AWS Account"]
        SSM["AWS SSM Session Manager"]
        subgraph VPC["VPC - private subnets only, no IGW route, no NAT"]
            EP["VPC Endpoints: ECR, S3, STS, SSM, KMS, Logs, EC2"]
            subgraph EKS["EKS cluster - private API endpoint"]
                subgraph MON["namespace: monitoring"]
                    PROM["Prometheus"]
                    GRAF["Grafana OSS 13.3.0"]
                end
                subgraph APP["namespace: workloads"]
                    DEMO["demo-app"]
                end
            end
        end
        KMS["KMS CMK"]
        ECR["ECR - mirrored images"]
    end

    U -- "SSM session / port-forward" --> SSM
    SSM --> VPC
    PROM -- "scrape /metrics" --> DEMO
    GRAF -- "PromQL" --> PROM
    VPC --- EP
    EP --- ECR
    KMS -. "encrypts EBS, secrets, logs" .-> EKS
```

**Key properties**

- The VPC has **no route to the internet**. AWS APIs are reached through VPC endpoints, and container images are pulled from a private ECR that is pre-populated by a mirror script.
- **No inbound path exists.** Humans reach Grafana only by tunneling through SSM, then using `kubectl port-forward` to a `ClusterIP` service.
- Prometheus and Grafana are the only stateful components. Both use KMS-encrypted EBS volumes.

---

## 4. Low-Level Architecture (LLD)

### 4.1 AWS network, IAM and KMS

```mermaid
flowchart TB
    subgraph VPC["VPC 10.0.0.0/16"]
        subgraph AZA["AZ a"]
            PSA["Private subnet a: EKS nodes"]
            EPA["Interface endpoint ENIs"]
        end
        subgraph AZB["AZ b - optional, cost trade-off"]
            PSB["Private subnet b: EKS nodes"]
            EPB["Interface endpoint ENIs"]
        end
        S3GW["S3 gateway endpoint - no hourly cost"]
        SGEP["SG: endpoints allow 443 from node SG only"]
        SGN["SG: nodes - no 0.0.0.0/0 ingress"]
    end

    subgraph IAM["IAM"]
        NODE["Node role: ECR read-only, SSM core"]
        IRSA1["Role: EBS CSI driver"]
        IRSA2["Role: Grafana - no AWS perms by default"]
        OPS["Operator role: ssm:StartSession, eks:DescribeCluster"]
    end

    KMS["KMS CMK: EBS, K8s secrets envelope, CloudWatch Logs"]
    ECR["ECR private repos"]

    PSA --> EPA
    PSB --> EPB
    PSA --> S3GW
    EPA --- SGEP
    SGN --- PSA
    NODE --> ECR
    IRSA1 --> KMS
    OPS -. "SSM session" .-> PSA
```

Planned endpoint set (documented in `terraform-notes/`; Terraform itself is out of scope for this repo's GitOps layer):

| Endpoint | Type | Purpose |
|---|---|---|
| `s3` | Gateway | ECR layer storage |
| `ecr.api`, `ecr.dkr` | Interface | Image pulls |
| `sts` | Interface | IRSA token exchange |
| `ssm`, `ssmmessages`, `ec2messages` | Interface | Session Manager |
| `ec2` | Interface | EBS CSI driver |
| `kms` | Interface | Encryption operations |
| `logs` | Interface | Control-plane and node logs (optional) |

### 4.2 Kubernetes network policies and scraping

```mermaid
flowchart LR
    subgraph NSMON["namespace: monitoring - default deny all"]
        GRAF["Grafana :3000"]
        PROM["Prometheus :9090"]
        KSM["kube-state-metrics :8080"]
        NE["node-exporter :9100"]
    end
    subgraph NSDEMO["namespace: workloads - default deny all"]
        DEMO["demo-app :8080 /metrics"]
    end
    DNS["kube-dns :53"]
    PF["kubectl port-forward via API server"]

    PF -- "not filtered by NetworkPolicy" --> GRAF
    GRAF -- "allow 9090" --> PROM
    PROM -- "allow scrape" --> KSM
    PROM -- "allow scrape" --> NE
    PROM -- "allow 8080 cross-ns" --> DEMO
    GRAF -. "allow 53" .-> DNS
    PROM -. "allow 53" .-> DNS
    GRAF -. "egress to internet: DENIED" .-> X["Internet"]
```

Policy intent:

1. **Default deny** ingress and egress in every namespace.
2. **Allow-list only:** DNS, Grafana → Prometheus, and Prometheus → scrape targets. `kubectl port-forward` traffic reaches pods through the kubelet and is not subject to NetworkPolicy, so it is governed by Kubernetes RBAC (`pods/portforward`) instead.
3. **No egress to the internet** from any pod. Grafana's plugin installation and update checks are disabled in config to match.
4. Prometheus uses `ServiceMonitor`-style discovery or static annotations (decided in Phase 2).

---

## 5. Incident → Notebook → Postmortem workflow

```mermaid
sequenceDiagram
    autonumber
    participant D as demo-app
    participant P as Prometheus
    participant A as Alert rule
    participant E as Engineer
    participant G as Grafana Notebook
    participant R as Repo docs/postmortems

    D->>P: metrics (latency, errors, saturation)
    P->>A: rule evaluates, SLO burn detected
    A-->>E: alert fires, visible in Grafana UI
    E->>G: open Notebook from template, write the question first
    E->>G: add PromQL cells and panels as evidence
    E->>G: write reasoning next to each piece of evidence
    G->>G: share with responders, edit together
    E->>G: conclusion cell: cause, impact, fixes
    E->>R: export notebook via API, commit as postmortem
    R-->>E: reviewed via pull request
```

**Notebook structure (template to be added in `docs/notebooks/`)**

1. **Question:** one sentence, written before any query is run.
2. **Evidence:** PromQL cells and panels, each followed by a short interpretation.
3. **Reasoning:** hypotheses ruled in or out, with the evidence for each.
4. **Conclusion and actions:** cause, blast radius, follow-ups.

Because Notebooks cannot live in folders and are stored in Grafana's database, a script will export them through the Notebooks API to `docs/notebooks/` and `docs/postmortems/`. Git becomes the durable record and survives teardown.

---

## 6. Security design

| Layer | Control |
|---|---|
| Network | Private subnets only, no IGW route, no NAT. Security groups with no `0.0.0.0/0` ingress. |
| Access | SSM Session Manager (IAM-authenticated, audited) or `kubectl port-forward`. No SSH, no public IPs. |
| Kubernetes API | Private endpoint only. |
| Pod networking | Default-deny NetworkPolicies, explicit allow-list. |
| Pod hardening | Pod Security Admission `restricted`, non-root, read-only root filesystem, dropped capabilities, `seccompProfile: RuntimeDefault`. |
| Data at rest | KMS CMK for EBS volumes, Kubernetes secret envelope encryption and logs. |
| Identity | IRSA (or EKS Pod Identity), least privilege, no static AWS keys. |
| Grafana | Anonymous access off, admin credential from a Kubernetes Secret, RBAC for notebooks, plugin installs and update checks disabled. |
| Supply chain | Images mirrored to private ECR and pinned by digest. CI runs manifest linting, config scanning and secret scanning. |
| CI auth | GitHub Actions OIDC to AWS, no long-lived keys in the repo. |

---

## 7. Cost-control design

The goal is that **an idle environment costs almost nothing** and **nothing is left running by accident**.

### What is deliberately absent

| Not used | Why it matters |
|---|---|
| **NAT Gateway** | Charges hourly plus per GB processed, regardless of traffic. Replaced by VPC endpoints and a private ECR mirror. |
| **ALB / NLB** | Hourly plus capacity-unit charges. Replaced by SSM plus `port-forward`. |
| **Public IPv4 addresses** | Public IPv4 is billed. Nodes have none. |
| **Managed Grafana / managed Prometheus** | Self-managed on small nodes keeps the bill predictable. |

### Honest caveat

Interface VPC endpoints **are billed** hourly per endpoint per AZ plus data processed. The design reduces this by using the free S3 gateway endpoint, running a **single AZ** for the demo profile, and only creating endpoints that are required. Verify current regional pricing with the AWS Pricing Calculator before deploying.

### Controls

1. **Teardown workflow** (`.github/workflows/teardown.yml`, planned): manually dispatched, authenticates via OIDC, deletes workloads first (to release EBS volumes), then infrastructure, then verifies nothing billable remains (volumes, snapshots, endpoints, ENIs, log groups).
2. **TTL tagging:** every resource carries `ttl` and `owner` tags. A scheduled workflow can flag or destroy expired environments.
3. **Right-sized defaults:** small node group, short Prometheus retention, small PVCs, `gp3` volumes.
4. **Budget alarm:** documented in `terraform-notes/` as an AWS Budget with email notification.
5. **Cost review checklist:** `docs/` will include a pre-flight and post-teardown checklist.

---

## 8. Repository layout

```text
grafana-notebooks-sre-stack/
├── README.md
├── manifests/                 # GitOps-friendly Kubernetes manifests (Kustomize)
│   ├── base/                  # namespaces, PSA labels, shared config
│   ├── monitoring/            # Prometheus, kube-state-metrics, node-exporter, rules
│   ├── grafana/               # Grafana deployment, config, provisioning, dashboards
│   ├── networkpolicies/       # default-deny and allow-list policies
│   └── security/              # RBAC, ServiceAccounts, quotas, limit ranges
├── terraform-notes/           # AWS design notes: VPC, endpoints, EKS, KMS, IAM (no apply here)
├── demo-app/                  # instrumented app with failure injection
├── scripts/                   # image mirroring, SSM tunnel helper, notebook export, teardown checks
├── docs/
│   ├── adr/                   # architecture decision records
│   ├── notebooks/             # exported notebook JSON and the investigation template
│   └── postmortems/           # postmortems generated from notebooks
└── .github/
    └── workflows/             # lint and scan, teardown, TTL reaper
```

---

## 9. Roadmap

| Phase | Deliverable | Status |
|---|---|---|
| 1 | Folder structure, README, HLD/LLD diagrams | **Done** |
| 2 | Kubernetes manifests (monitoring, Grafana, network policies, security) | **Done** (not yet applied to a cluster) |
| 3 | Demo app with failure injection, incident, port-forward and cleanup scripts | **Done** (not yet run on a cluster) |
| 4 | Terraform design notes and endpoint list | Planned |
| 5 | Remaining scripts: image mirror, notebook export | Planned |
| 6 | GitHub Actions: lint/scan, teardown, TTL reaper | Planned |
| 7 | Sample incident, notebook template and postmortem | Planned |

---

## 10. Known trade-offs

- **Preview features:** Notebooks and cross-dashboard variables are public preview. Expect behavior and API changes between releases.
- **No Assistant:** Without egress, AI-assisted investigation is unavailable by design.
- **Single AZ demo profile:** Cheaper, but not highly available.
- **Notebook persistence:** Notebooks live in Grafana's database, so they are exported to Git rather than trusted to survive teardown.
- **Image mirroring:** Zero egress means every image and chart must be mirrored into ECR ahead of time.
