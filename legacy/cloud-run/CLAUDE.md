# Repository & GCP Free-Tier Guardrails

- Build the complete project defined in PROJECT_SPEC.md.
- Target GCP Cloud Run (scale-to-zero, min-instances=0) in us-central1.
- NEVER provision Cloud SQL, NAT Gateways, or external HTTP(S) Load Balancers.
- Use GitHub Actions with Workload Identity Federation (OIDC) for GCP authentication.
- Never hardcode credentials or API keys; reference GitHub Actions Secrets or GCP Secret Manager.
- Keep Artifact Registry storage under the 0.5 GB Always Free limit and include a teardown script.
