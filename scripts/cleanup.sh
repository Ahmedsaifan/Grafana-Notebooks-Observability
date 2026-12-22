#!/usr/bin/env bash
# Remove everything this lab created INSIDE Kubernetes, in an order that also removes the EBS
# volumes behind the PVCs, then check AWS for anything still billing.
#
# What this does NOT do: delete the EKS cluster, node group, VPC, VPC endpoints, KMS key, ECR
# repositories, log groups or SSM host. Those belong to the infrastructure teardown workflow
# (terraform-notes/). Run this script FIRST, while the EBS CSI driver is still alive, or the
# volumes are orphaned and keep billing.
set -euo pipefail

NAMESPACES=(workloads monitoring)   # workloads first, then the monitoring stack
STORAGE_CLASS="gp3-kms"
PV_TIMEOUT=300
ASSUME_YES=0
DRY_RUN=0
AWS_REPORT=0
LOCAL=0
CONTEXT=""

usage() {
  cat <<EOF
Usage: $(basename "$0") [options]

  --yes          do not ask for confirmation
  --dry-run      print what would be done, change nothing
  --local        local cluster (k3d/K3s): skip every AWS check
  --aws-report   after cleanup, list NAT gateways, load balancers, endpoints and volumes
                 (needs the aws CLI; set VPC_ID and AWS_REGION/AWS_DEFAULT_REGION)
  --context NAME kubectl context to use
  -h, --help     show this help

Deletes namespaces: ${NAMESPACES[*]}
Deletes cluster-scoped: StorageClass $STORAGE_CLASS, ClusterRole/ClusterRoleBinding kube-state-metrics
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --yes) ASSUME_YES=1 ;;
    --dry-run) DRY_RUN=1 ;;
    --aws-report) AWS_REPORT=1 ;;
    --local) LOCAL=1 ;;
    --context) CONTEXT="${2:?--context needs a value}"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

command -v kubectl >/dev/null || { echo "kubectl not found" >&2; exit 1; }
KC=(kubectl)
[[ -n "$CONTEXT" ]] && KC+=(--context "$CONTEXT")

run() {
  if [[ "$DRY_RUN" -eq 1 ]]; then echo "[dry-run] $*"; else "$@"; fi
}

"${KC[@]}" get namespaces >/dev/null 2>&1 || { echo "Cannot reach the cluster with the current kubectl context." >&2; exit 1; }
CTX="$("${KC[@]}" config current-context 2>/dev/null || echo unknown)"

# ---- confirmation -----------------------------------------------------------------------
echo "Cluster context : $CTX"
echo "Will delete     : namespaces ${NAMESPACES[*]} (including all PVCs and their EBS volumes)"
if [[ "$ASSUME_YES" -ne 1 && "$DRY_RUN" -ne 1 ]]; then
  [[ -t 0 ]] || { echo "Not a terminal: pass --yes to confirm non-interactively." >&2; exit 1; }
  read -r -p "Type the context name to confirm: " ANSWER
  [[ "$ANSWER" == "$CTX" ]] || { echo "Context name did not match. Aborting." >&2; exit 1; }
fi

# ---- 1. namespaces (cascades to workloads, PVCs, PVs, EBS volumes) ----------------------
for ns in "${NAMESPACES[@]}"; do
  echo "Deleting namespace $ns..."
  run "${KC[@]}" delete namespace "$ns" --ignore-not-found --wait=true --timeout=300s \
    || echo "Warning: namespace $ns did not finish deleting within 300s." >&2
done

# ---- 2. wait for the PersistentVolumes (the EBS CSI driver deletes the volumes) ---------
NS_RE="^($(IFS='|'; echo "${NAMESPACES[*]}"))$"
pending_pvs() {
  "${KC[@]}" get pv -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.claimRef.namespace}{"\t"}{.spec.persistentVolumeReclaimPolicy}{"\n"}{end}' 2>/dev/null \
    | awk -F'\t' -v re="$NS_RE" '$2 ~ re {print $1 " (reclaimPolicy=" $3 ")"}'
}

if [[ "$DRY_RUN" -eq 1 ]]; then
  echo "[dry-run] would wait up to ${PV_TIMEOUT}s for PersistentVolumes of ${NAMESPACES[*]} to disappear"
else
  echo "Waiting for PersistentVolumes to be released..."
  WAITED=0
  while [[ -n "$(pending_pvs)" && "$WAITED" -lt "$PV_TIMEOUT" ]]; do
    sleep 5
    WAITED=$((WAITED + 5))
  done
  LEFT="$(pending_pvs)"
  if [[ -n "$LEFT" ]]; then
    echo "WARNING: PersistentVolumes still present (their EBS volumes may keep billing):" >&2
    echo "$LEFT" | sed 's/^/  /' >&2
    LEFTOVER=1
  fi
fi
LEFTOVER="${LEFTOVER:-0}"

# ---- 3. cluster-scoped leftovers --------------------------------------------------------
run "${KC[@]}" delete storageclass "$STORAGE_CLASS" --ignore-not-found
run "${KC[@]}" delete clusterrolebinding kube-state-metrics --ignore-not-found
run "${KC[@]}" delete clusterrole kube-state-metrics --ignore-not-found

# ---- 4. verify EBS volumes in AWS -------------------------------------------------------
if [[ "$LOCAL" -eq 1 ]]; then
  AWS_REPORT=0   # local cluster: there are no AWS resources to check
elif command -v aws >/dev/null 2>&1; then
  echo
  echo "Checking AWS for EBS volumes created for these namespaces..."
  VOLS="$(aws ec2 describe-volumes \
    --filters "Name=tag:kubernetes.io/created-for/pvc/namespace,Values=$(IFS=,; echo "${NAMESPACES[*]}")" \
    --query 'Volumes[].[VolumeId,State,Size]' --output text 2>&1)" || {
      echo "Could not query AWS: $VOLS" >&2; VOLS=""; }
  if [[ -n "$VOLS" ]]; then
    echo "WARNING: these EBS volumes still exist (VolumeId State SizeGiB):" >&2
    echo "$VOLS" | sed 's/^/  /' >&2
    LEFTOVER=1
  else
    echo "  none found"
  fi
else
  echo
  echo "aws CLI not found; verify manually that no EBS volumes remain:"
  echo "  aws ec2 describe-volumes --filters Name=tag:kubernetes.io/created-for/pvc/namespace,Values=$(IFS=,; echo "${NAMESPACES[*]}") --query 'Volumes[].VolumeId'"
fi

# ---- 5. optional account-level report ---------------------------------------------------
if [[ "$AWS_REPORT" -eq 1 ]]; then
  command -v aws >/dev/null 2>&1 || { echo "--aws-report needs the aws CLI" >&2; exit 1; }
  : "${VPC_ID:?Set VPC_ID for --aws-report}"
  echo
  echo "AWS billing check for $VPC_ID"
  echo "- NAT gateways (expect none):"
  aws ec2 describe-nat-gateways --filter "Name=vpc-id,Values=$VPC_ID" "Name=state,Values=pending,available" \
    --query 'NatGateways[].NatGatewayId' --output text || true
  echo "- Load balancers (expect none):"
  aws elbv2 describe-load-balancers --query "LoadBalancers[?VpcId=='$VPC_ID'].LoadBalancerArn" --output text || true
  echo "- Interface VPC endpoints (billed hourly; removed by the infrastructure teardown):"
  aws ec2 describe-vpc-endpoints --filters "Name=vpc-id,Values=$VPC_ID" "Name=vpc-endpoint-type,Values=Interface" \
    --query 'VpcEndpoints[].[VpcEndpointId,ServiceName]' --output text || true
  echo "- Unattached EBS volumes in this region (expect none):"
  aws ec2 describe-volumes --filters Name=status,Values=available --query 'Volumes[].VolumeId' --output text || true
  echo "- Elastic IPs not associated with anything (billed):"
  aws ec2 describe-addresses --query 'Addresses[?AssociationId==`null`].PublicIp' --output text || true
fi

# ---- summary ----------------------------------------------------------------------------
echo
if [[ "$DRY_RUN" -eq 1 ]]; then
  echo "Dry run finished. Nothing was changed."
  exit 0
fi
if [[ "$LEFTOVER" -ne 0 ]]; then
  echo "Cleanup finished WITH WARNINGS above. Resolve them before destroying the cluster." >&2
  exit 1
fi
if [[ "$LOCAL" -eq 1 ]]; then
  cat <<EOF
Local cleanup complete: namespaces, PVCs and PVs are gone. Nothing here costs money.
To remove the cluster itself: k3d cluster delete evidence-lab
EOF
  exit 0
fi
cat <<EOF
Kubernetes-side cleanup complete: namespaces, PVCs, PVs and EBS volumes are gone.

Charges can still come from what this script does not touch. Run the infrastructure teardown
next, then re-run with --aws-report to confirm:
  - EKS cluster and node group
  - Interface VPC endpoints (hourly), KMS key (schedule deletion), ECR images, log groups
  - The SSM-managed host, if you created one
EOF
