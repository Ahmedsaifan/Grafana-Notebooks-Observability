#!/usr/bin/env bash
# Forward a local port to Grafana (or Prometheus) in the cluster, bound to loopback only.
# Nothing is exposed publicly: there is no load balancer, and the forward lives only as long as
# this process.
set -euo pipefail

NAMESPACE="${NAMESPACE:-monitoring}"
TARGET="grafana"
LOCAL_PORT=""
CONTEXT=""

usage() {
  cat <<EOF
Usage: $(basename "$0") [--target grafana|prometheus] [--port N] [--context NAME]

  --target   what to forward (default: grafana)
  --port     local port (default: 3000 for grafana, 9090 for prometheus)
  --context  kubectl context to use

Environment: NAMESPACE (default monitoring), SSM_INSTANCE_ID (used in the printed SSM commands)
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --target) TARGET="${2:?--target needs a value}"; shift ;;
    --port) LOCAL_PORT="${2:?--port needs a value}"; shift ;;
    --context) CONTEXT="${2:?--context needs a value}"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

case "$TARGET" in
  grafana)    SVC=grafana;    REMOTE_PORT=3000 ;;
  prometheus) SVC=prometheus; REMOTE_PORT=9090 ;;
  *) echo "--target must be grafana or prometheus" >&2; exit 2 ;;
esac
LOCAL_PORT="${LOCAL_PORT:-$REMOTE_PORT}"
[[ "$LOCAL_PORT" =~ ^[0-9]+$ && "$LOCAL_PORT" -ge 1024 && "$LOCAL_PORT" -le 65535 ]] \
  || { echo "--port must be a number between 1024 and 65535" >&2; exit 2; }

command -v kubectl >/dev/null || { echo "kubectl not found" >&2; exit 1; }
KC=(kubectl)
[[ -n "$CONTEXT" ]] && KC+=(--context "$CONTEXT")

# ---- checks -----------------------------------------------------------------------------
"${KC[@]}" -n "$NAMESPACE" get service "$SVC" >/dev/null 2>&1 \
  || { echo "Service $NAMESPACE/$SVC not found. Is the stack deployed? (kubectl apply -k manifests/)" >&2; exit 1; }

READY_IP="$("${KC[@]}" -n "$NAMESPACE" get endpoints "$SVC" -o jsonpath='{.subsets[0].addresses[0].ip}' 2>/dev/null || true)"
if [[ -z "$READY_IP" ]]; then
  echo "Warning: $SVC has no ready pods yet. The forward will start but fail until one is Ready." >&2
  echo "         Check: kubectl -n $NAMESPACE get pods" >&2
  if [[ "$TARGET" == "grafana" ]]; then
    echo "         Grafana waits for the Secret grafana-admin-credentials (see manifests/README.md)." >&2
  fi
fi

if (exec 3<>"/dev/tcp/127.0.0.1/$LOCAL_PORT") 2>/dev/null; then
  echo "Local port $LOCAL_PORT is already in use. Choose another with --port." >&2
  exit 1
fi

INSTANCE="${SSM_INSTANCE_ID:-<instance-id>}"

cat <<EOF
Forwarding http://127.0.0.1:$LOCAL_PORT  ->  $NAMESPACE/svc/$SVC:$REMOTE_PORT
Bound to loopback only. Press Ctrl-C to stop.

Open http://localhost:$LOCAL_PORT in Chrome or Firefox (secure cookies are not kept by Safari
over plain HTTP).
EOF

if [[ "$TARGET" == "grafana" ]]; then
  cat <<EOF
Login: user and password are in the Secret grafana-admin-credentials:
  kubectl -n $NAMESPACE get secret grafana-admin-credentials -o jsonpath='{.data.admin-user}' | base64 -d; echo
  kubectl -n $NAMESPACE get secret grafana-admin-credentials -o jsonpath='{.data.admin-password}' | base64 -d; echo
EOF
fi

cat <<EOF

----------------------------------------------------------------------------------------
Using AWS SSM Session Manager (cluster API reachable only from inside the VPC)
----------------------------------------------------------------------------------------
Two hops: kubectl port-forward runs ON the SSM-managed host, and a second SSM session
carries that port to your laptop.

  1. Shell on the host (terminal 1):
       aws ssm start-session --target $INSTANCE
     then on the host, run this script (keep it running):
       ./scripts/port-forward.sh --target $TARGET --port $LOCAL_PORT

  2. Tunnel to your laptop (terminal 2, on your laptop):
       aws ssm start-session --target $INSTANCE \\
         --document-name AWS-StartPortForwardingSession \\
         --parameters 'portNumber=$LOCAL_PORT,localPortNumber=$LOCAL_PORT'

  3. Browse http://localhost:$LOCAL_PORT on your laptop.

Both sessions end when you close them; nothing stays open.
----------------------------------------------------------------------------------------

EOF

exec "${KC[@]}" -n "$NAMESPACE" port-forward --address 127.0.0.1 "svc/$SVC" "$LOCAL_PORT:$REMOTE_PORT"
