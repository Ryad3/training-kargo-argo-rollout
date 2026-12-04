#!/usr/bin/env bash
# Creates a local Kubernetes cluster with kind for the workshop.
#
# Using something else (minikube, Docker Desktop, OrbStack...)? Skip this
# script and run install-tools.sh against your own cluster.
#
# Environment variables:
#   CLUSTER_NAME  name of the kind cluster         (default: workshop)
#   HTTP_PORT     host port mapped to the Gateway  (default: 80)
set -euo pipefail

CLUSTER_NAME="${CLUSTER_NAME:-workshop}"
HTTP_PORT="${HTTP_PORT:-80}"

for cmd in docker kind kubectl; do
  command -v "$cmd" >/dev/null || { echo "error: '$cmd' is required but not installed" >&2; exit 1; }
done
docker info >/dev/null 2>&1 || { echo "error: Docker is not running" >&2; exit 1; }

if kind get clusters 2>/dev/null | grep -qx "$CLUSTER_NAME"; then
  echo "Cluster '$CLUSTER_NAME' already exists, nothing to do."
else
  # kind has no LoadBalancer implementation, so the Envoy proxy Service is a
  # NodePort (30080, see install-tools.sh) and the host port $HTTP_PORT is mapped
  # straight to it. The 'ingress-ready' node label tells install-tools.sh to do so.
  kind create cluster --name "$CLUSTER_NAME" --wait 120s --config - <<EOF
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
nodes:
  - role: control-plane
    kubeadmConfigPatches:
      - |
        kind: InitConfiguration
        nodeRegistration:
          kubeletExtraArgs:
            node-labels: "ingress-ready=true"
    extraPortMappings:
      - containerPort: 30080
        hostPort: ${HTTP_PORT}
        protocol: TCP
EOF
fi

kubectl config use-context "kind-${CLUSTER_NAME}" >/dev/null
kubectl wait --for=condition=Ready nodes --all --timeout=120s

echo
echo "Cluster '$CLUSTER_NAME' is ready (context: kind-${CLUSTER_NAME})."
echo "Next step: ./install-tools.sh"
