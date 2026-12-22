# Repository instructions for AI assistants (GitHub Copilot, Gemini, others)

These rules apply to every change in this repository. If a request conflicts with a rule here, stop and ask instead of working around it.

## What this repository is

A hardened Grafana OSS 13.3.0 + Prometheus incident lab for Kubernetes, plus a small Python `demo-app`.

- Grafana and Prometheus run on **Kubernetes** (`manifests/`), never on Cloud Run.
- Only `demo-app` is deployed to **GCP Cloud Run** (`.github/workflows/deploy.yml`, guide in `docs/gcp-free-tier-deploy.md`).

## Hard cost limits (GCP Always Free). Never change these

| Setting | Required value |
|---|---|
| Region | `us-central1` (or `us-east1`, `us-west1`) |
| `--min-instances` | `0` (an idle minimum instance is billed) |
| `--max-instances` | `1` or `2`, never higher |
| CPU billing | request-based: `--cpu-throttling`, never `--no-cpu-throttling` |
| `--no-cpu-boost` | keep |
| Size | 1 vCPU, 256 MiB for `demo-app` |

Do not add: Cloud SQL, Cloud NAT, load balancers, static IPs, VPC connectors, Cloud Build, Container Scanning, or `gcloud run deploy --source`.
If a task seems to need one of these, say so and propose a free alternative.

## Security rules

- **No secrets in the repository**: no passwords, tokens, keys, or `.env` files, not even as examples. Use GitHub repository variables for identifiers, Secret Manager for secrets (`--set-secrets`), and Kubernetes Secrets created out-of-band.
- **No service-account keys.** GitHub Actions authenticates with Workload Identity Federation only.
- Do not widen IAM. The deploy account holds `roles/run.developer`, `roles/artifactregistry.writer` on one repository, and `roles/iam.serviceAccountUser` on the runtime account. Do not add `allUsers`, `Owner`, or `Editor`.
- Containers run as non-root, with `readOnlyRootFilesystem: true`, `allowPrivilegeEscalation: false`, all capabilities dropped and `seccompProfile: RuntimeDefault`. The `monitoring` and `workloads` namespaces enforce Pod Security `restricted`.
- Keep default-deny NetworkPolicies. Only add narrow allow rules.
- Never print or paste a credential into a comment, a log line or a chat.

## Cloud Run specifics

- Cloud Run reserves URL paths ending in `z` (for example `/healthz`). Use `/health` for Cloud Run probes and smoke tests.
- Grafana keeps sessions and notebooks in its own database. On Cloud Run that is a per-instance temporary disk, so **more than one instance causes random logouts**. Do not raise instances to fix it.

## Working style

- Make one focused change at a time and say which file you changed.
- Finish each task with a check, and show its output:
  - YAML: `python3 -c "import yaml,sys; list(yaml.safe_load_all(open(sys.argv[1])))" FILE`
  - Shell: `bash -n scripts/FILE.sh`
  - Manifests: `kubectl kustomize manifests/` and `kubectl kustomize demo-app/k8s`
  - Deploy settings: `gcloud run services describe SERVICE --region REGION` and confirm min 0 / max <= 2
- Do not claim something works unless you ran it. Say "not tested" otherwise.
