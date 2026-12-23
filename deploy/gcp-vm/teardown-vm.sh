#!/usr/bin/env bash
# Remove everything setup-vm.sh created. Dry run by default; pass --yes to delete.
#   deploy/gcp-vm/teardown-vm.sh [--yes] [--keep-secret]
set -euo pipefail
PROJECT_ID="${PROJECT_ID:-$(gcloud config get-value project 2>/dev/null)}"
REGION="${REGION:-us-central1}"; ZONE="${ZONE:-us-central1-a}"
VM_NAME="${VM_NAME:-lab-vm}"; VM_SA_NAME="${VM_SA_NAME:-lab-vm}"
ADMIN_SECRET="${ADMIN_SECRET:-lab-grafana-admin-password}"
YES=0; KEEP_SECRET=0
for a in "$@"; do case "$a" in
  --yes) YES=1 ;; --keep-secret) KEEP_SECRET=1 ;;
  *) echo "unknown argument: $a" >&2; exit 2 ;; esac; done
[ -n "$PROJECT_ID" ] || { echo "No project set. Run: gcloud config set project <PROJECT_ID>" >&2; exit 1; }
run() { if [ "$YES" = 1 ]; then "$@" || echo "  (ignored: $?)"; else printf '+ %s\n' "$*"; fi; }
[ "$YES" = 1 ] || echo "DRY RUN (nothing deleted). Add --yes to delete."
run gcloud compute instances delete "$VM_NAME" --zone "$ZONE" --project "$PROJECT_ID" --quiet --delete-disks=all
run gcloud compute firewall-rules delete allow-iap-lab --project "$PROJECT_ID" --quiet
run gcloud iam service-accounts delete "$VM_SA_NAME@$PROJECT_ID.iam.gserviceaccount.com" --project "$PROJECT_ID" --quiet
[ "$KEEP_SECRET" = 1 ] || run gcloud secrets delete "$ADMIN_SECRET" --project "$PROJECT_ID" --quiet
echo "Then check: gcloud compute instances list; gcloud compute disks list; gcloud compute addresses list"
