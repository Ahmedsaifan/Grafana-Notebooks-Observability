#!/usr/bin/env bash
# One-time setup of the incident lab on a single Always Free e2-micro VM. Run it from
# Cloud Shell (it has gcloud and Docker), from the repository root:
#   DRY_RUN=1 deploy/gcp-vm/setup-vm.sh     # print every command, change nothing
#   deploy/gcp-vm/setup-vm.sh
#
# Free-tier shape: 1 e2-micro in us-central1, 30 GB pd-standard boot disk, NO external IP
# (an external IPv4 address is billed), reached through an IAP tunnel. No container registry:
# the images are built here and streamed to the VM over the tunnel with `docker load`.
# Safe to re-run: existing resources are kept, and the images are streamed again.
set -euo pipefail

PROJECT_ID="${PROJECT_ID:-$(gcloud config get-value project 2>/dev/null)}"
REGION="${REGION:-us-central1}"
ZONE="${ZONE:-us-central1-a}"
VM_NAME="${VM_NAME:-lab-vm}"
VM_SA_NAME="${VM_SA_NAME:-lab-vm}"
ADMIN_SECRET="${ADMIN_SECRET:-lab-grafana-admin-password}"
NETWORK="${NETWORK:-default}"
DRY_RUN="${DRY_RUN:-0}"

[ -n "$PROJECT_ID" ] || { echo "Set PROJECT_ID or run: gcloud config set project <PROJECT_ID>" >&2; exit 1; }
case "$REGION" in us-central1|us-east1|us-west1) ;; *) echo "Free e2-micro needs us-central1, us-east1 or us-west1" >&2; exit 1 ;; esac
case "$ZONE" in "$REGION"-*) ;; *) echo "ZONE must be inside REGION" >&2; exit 1 ;; esac

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
VM_SA="$VM_SA_NAME@$PROJECT_ID.iam.gserviceaccount.com"
SSH=(gcloud compute ssh "$VM_NAME" --zone "$ZONE" --project "$PROJECT_ID" --tunnel-through-iap --quiet)

run() { if [ "$DRY_RUN" = 1 ]; then printf '+ %s\n' "$*"; else "$@"; fi; }
exists() { [ "$DRY_RUN" = 1 ] && return 1; "$@" >/dev/null 2>&1; }
step() { printf '\n== %s\n' "$*"; }

echo "project=$PROJECT_ID region=$REGION zone=$ZONE vm=$VM_NAME dry_run=$DRY_RUN"

step "1. APIs"
run gcloud services enable compute.googleapis.com iap.googleapis.com secretmanager.googleapis.com --project "$PROJECT_ID"

step "2. Build three images locally (needs Docker; Cloud Shell has it)"
run docker build --provenance=false -f deploy/gcp-vm/Dockerfile.grafana -t grafana-lab:lab .
run docker build --provenance=false -f deploy/gcp-vm/Dockerfile.prometheus -t prometheus-lab:lab .
run docker build --provenance=false -f demo-app/Dockerfile -t demo-app:lab demo-app

step "3. Admin password secret (generated here, never printed)"
if ! exists gcloud secrets describe "$ADMIN_SECRET" --project "$PROJECT_ID"; then
  run gcloud secrets create "$ADMIN_SECRET" --replication-policy automatic --project "$PROJECT_ID"
  if [ "$DRY_RUN" = 1 ]; then
    echo "+ openssl rand -base64 24 | tr -d '\\n' | gcloud secrets versions add $ADMIN_SECRET --data-file=-"
  else
    openssl rand -base64 24 | tr -d '\n' | gcloud secrets versions add "$ADMIN_SECRET" --data-file=- --project "$PROJECT_ID"
  fi
fi

step "4. VM service account: read access to the one secret, no project roles"
exists gcloud iam service-accounts describe "$VM_SA" --project "$PROJECT_ID" || \
  run gcloud iam service-accounts create "$VM_SA_NAME" --display-name "Lab VM runtime" --project "$PROJECT_ID"
run gcloud secrets add-iam-policy-binding "$ADMIN_SECRET" --project "$PROJECT_ID" \
  --member "serviceAccount:$VM_SA" --role roles/secretmanager.secretAccessor

step "5. Network: private Google access (the VM has no external IP but must reach Secret Manager) and an IAP-only firewall rule"
run gcloud compute networks subnets update "$NETWORK" --region "$REGION" --enable-private-ip-google-access --project "$PROJECT_ID"
exists gcloud compute firewall-rules describe allow-iap-lab --project "$PROJECT_ID" || \
  run gcloud compute firewall-rules create allow-iap-lab --project "$PROJECT_ID" --network "$NETWORK" \
    --direction INGRESS --action ALLOW --rules tcp:22,tcp:3000 \
    --source-ranges 35.235.240.0/20 --target-tags lab-vm

step "6. The VM: e2-micro, pd-standard, no external IP"
if ! exists gcloud compute instances describe "$VM_NAME" --zone "$ZONE" --project "$PROJECT_ID"; then
  run gcloud compute instances create "$VM_NAME" --project "$PROJECT_ID" --zone "$ZONE" \
    --machine-type e2-micro --image-family cos-stable --image-project cos-cloud \
    --boot-disk-size 30GB --boot-disk-type pd-standard \
    --network "$NETWORK" --no-address --tags lab-vm \
    --service-account "$VM_SA" --scopes cloud-platform \
    --shielded-secure-boot --shielded-vtpm --shielded-integrity-monitoring \
    --labels app=evidence-first-sre-lab \
    --metadata "lab-admin-secret=$ADMIN_SECRET,fault-mode=none,enable-oslogin=TRUE,google-logging-enabled=false,google-monitoring-enabled=false" \
    --metadata-from-file startup-script=deploy/gcp-vm/startup.sh
else
  echo "VM $VM_NAME already exists; keeping it."
fi

step "7. Wait for SSH over IAP (first time also creates an SSH key; leave the passphrase empty)"
if [ "$DRY_RUN" = 1 ]; then
  echo "+ ${SSH[*]} --command true   (retried up to 20 times)"
else
  for n in $(seq 1 20); do
    "${SSH[@]}" --command "true" 2>/dev/null && break
    [ "$n" = 20 ] && { echo "VM not reachable over IAP. Check the allow-iap-lab rule and roles/iap.tunnelResourceAccessor." >&2; exit 1; }
    echo "  not ready yet (attempt $n of 20), waiting 15s"; sleep 15
  done
fi

step "8. Stream the images to the VM (about 400 MB compressed; retried on failure)"
if [ "$DRY_RUN" = 1 ]; then
  echo "+ docker save grafana-lab:lab prometheus-lab:lab demo-app:lab | gzip | ${SSH[*]} --command 'gunzip | sudo docker load'"
else
  for n in 1 2 3 4; do
    if docker save grafana-lab:lab prometheus-lab:lab demo-app:lab | gzip | "${SSH[@]}" --command "gunzip | sudo docker load"; then break; fi
    [ "$n" = 4 ] && { echo "Streaming the images failed 4 times." >&2; exit 1; }
    echo "  stream failed (attempt $n of 4), retrying in 20s..." >&2; sleep 20
  done
fi

step "9. Start the lab on the VM"
if [ "$DRY_RUN" = 1 ]; then
  echo "+ ${SSH[*]} --command 'sudo bash -s -- all' < deploy/gcp-vm/startup.sh"
else
  "${SSH[@]}" --command "sudo bash -s -- all" < deploy/gcp-vm/startup.sh
fi

cat <<EOT

Done. Check it:
  gcloud compute ssh "$VM_NAME" --zone "$ZONE" --project "$PROJECT_ID" --tunnel-through-iap --command "sudo docker ps --format '{{.Names}} {{.Status}}'; free -m"
Open Grafana from a machine with gcloud and a browser (not from Cloud Shell):
  gcloud compute start-iap-tunnel "$VM_NAME" 3000 --local-host-port=localhost:3000 --zone "$ZONE" --project "$PROJECT_ID"
  then browse to http://localhost:3000   (user: admin)
Read the password in the Cloud Console: Security > Secret Manager > $ADMIN_SECRET > latest > View secret value.
EOT
