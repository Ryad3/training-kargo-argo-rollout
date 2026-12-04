#!/usr/bin/env bash
# Installs everything the workshop needs on the current kubectl context:
#   cert-manager, Envoy Gateway (+ a shared Gateway), Argo CD, Argo Rollouts
#   (with the Gateway API traffic router plugin), Prometheus and Kargo.
#
# Works on any cluster where a LoadBalancer Service gets an address
# (OrbStack, Docker Desktop...) or on the kind cluster made by create-cluster.sh.
# Otherwise, see the README to reach the Gateway with a port-forward. Safe to re-run: every step is an upgrade.
set -euo pipefail

cert_manager_version=1.21.3
envoy_gateway_version=v1.10.0
# Default Envoy proxy image tag of Envoy Gateway v1.10.0: update it when bumping the version.
envoy_proxy_tag=distroless-v1.40.2
argo_cd_chart_version=10.20.1
argo_rollouts_chart_version=2.43.12
argo_rollouts_extension_version=v0.4.1
gatewayapi_plugin_version=v0.18.0
prometheus_chart_version=31.0.0
kargo_chart_version=1.12.7

# Both UIs use 'admin' as password.
argocd_admin_password_bcrypt='$2a$10$5vm8wXaSdbuff0m9l21JdevzXBzJFPCi8sy6OOnpZMAG.fOXL7jvO'
kargo_admin_password_hash='$pbkdf2-sha256$600000$Fc8fnFyUR9wjfx7Mu0BuEA$IIOU/KwMqEZuFpq0uAGwJTLTgrI0Ep8g7p.XRgId3Ks'
kargo_token_signing_key='iwishtowashmyirishwristwatch'

step() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }

for cmd in kubectl helm; do
  command -v "$cmd" >/dev/null || { echo "error: '$cmd' is required but not installed" >&2; exit 1; }
done
kubectl cluster-info >/dev/null || { echo "error: cannot reach the cluster of context '$(kubectl config current-context)'" >&2; exit 1; }
echo "Installing on context: $(kubectl config current-context)"

# Exposes a Service on http://<host> through the shared Gateway.
expose() {
  local namespace=$1 service=$2 port=$3 host=$4
  kubectl apply -f - <<EOF
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: ${service}
  namespace: ${namespace}
spec:
  parentRefs:
    - name: eg
      namespace: envoy-gateway-system
  hostnames: ["${host}"]
  rules:
    - backendRefs:
        - name: ${service}
          port: ${port}
EOF
}

# ---------------------------------------------------------------------------
step "cert-manager (required by Kargo)"
helm upgrade --install cert-manager oci://quay.io/jetstack/charts/cert-manager \
  --version "$cert_manager_version" \
  --namespace cert-manager --create-namespace \
  --set crds.enabled=true

# ---------------------------------------------------------------------------
step "Envoy Gateway (also installs the Gateway API CRDs)"
helm upgrade --install eg oci://mirror.gcr.io/envoyproxy/gateway-helm \
  --version "$envoy_gateway_version" \
  --namespace envoy-gateway-system --create-namespace \
  -f - <<EOF
# Pull every image from mirror.gcr.io to avoid the Docker Hub rate limit: the
# registry override covers the operator and ratelimit images, while the proxy
# image has to be set explicitly.
global:
  imageRegistry: mirror.gcr.io
  images:
    envoyProxy:
      image: mirror.gcr.io/envoyproxy/envoy:${envoy_proxy_tag}
EOF

# On the kind cluster of create-cluster.sh (node label 'ingress-ready'), there is
# no LoadBalancer: the proxy Service is a NodePort mapped to the host instead.
envoy_service_type=LoadBalancer
envoy_service_patch=""
if [ -n "$(kubectl get nodes -l ingress-ready=true -o name)" ]; then
  envoy_service_type=NodePort
  envoy_service_patch='
        patch:
          type: StrategicMerge
          value:
            spec:
              ports:
                - name: http-80
                  port: 80
                  nodePort: 30080'
fi

kubectl apply -f - <<EOF
# Gives the Envoy proxy Service a fixed name, so that in-cluster clients (like
# the demo app load generator) can reach the Gateway at
# http://training-gateway.envoy-gateway-system.
apiVersion: gateway.envoyproxy.io/v1alpha1
kind: EnvoyProxy
metadata:
  name: eg
  namespace: envoy-gateway-system
spec:
  provider:
    type: Kubernetes
    kubernetes:
      envoyService:
        name: training-gateway
        type: ${envoy_service_type}${envoy_service_patch}
      # Same mirrored image as the Helm values above (this resource would otherwise
      # take precedence with the default Docker Hub image).
      envoyDeployment:
        container:
          image: mirror.gcr.io/envoyproxy/envoy:${envoy_proxy_tag}
---
apiVersion: gateway.networking.k8s.io/v1
kind: GatewayClass
metadata:
  name: eg
spec:
  controllerName: gateway.envoyproxy.io/gatewayclass-controller
  parametersRef:
    group: gateway.envoyproxy.io
    kind: EnvoyProxy
    name: eg
    namespace: envoy-gateway-system
---
# Shared Gateway: every app and UI of the workshop attaches an HTTPRoute to it.
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: eg
  namespace: envoy-gateway-system
spec:
  gatewayClassName: eg
  listeners:
    - name: http
      protocol: HTTP
      port: 80
      allowedRoutes:
        namespaces:
          from: All
EOF
kubectl -n envoy-gateway-system wait gateway/eg --for=condition=Programmed --timeout=180s

# ---------------------------------------------------------------------------
step "Argo CD (with the Argo Rollouts UI extension)"
helm upgrade --install argocd oci://ghcr.io/argoproj/argo-helm/argo-cd \
  --version "$argo_cd_chart_version" \
  --namespace argocd --create-namespace \
  -f - <<EOF
dex:
  enabled: false
notifications:
  enabled: false
configs:
  params:
    # TLS is not needed behind the local Gateway.
    server.insecure: true
  secret:
    argocdServerAdminPassword: '${argocd_admin_password_bcrypt}'
server:
  extensions:
    enabled: true
    extensionList:
      - name: argo-rollouts
        env:
          - name: EXTENSION_URL
            value: https://github.com/argoproj-labs/rollout-extension/releases/download/${argo_rollouts_extension_version}/extension.tar
EOF
expose argocd argocd-server 80 argocd.localhost

# ---------------------------------------------------------------------------
step "Argo Rollouts (with the Gateway API traffic router plugin)"
# The plugin is a binary downloaded by the controller: pick the nodes' arch.
node_arch="$(kubectl get nodes -o jsonpath='{.items[0].status.nodeInfo.architecture}')"
echo "Node architecture: ${node_arch}"

helm upgrade --install argo-rollouts oci://ghcr.io/argoproj/argo-helm/argo-rollouts \
  --version "$argo_rollouts_chart_version" \
  --namespace argo-rollouts --create-namespace \
  -f - <<EOF
controller:
  trafficRouterPlugins:
    - name: argoproj-labs/gatewayAPI
      location: https://github.com/argoproj-labs/rollouts-plugin-trafficrouter-gatewayapi/releases/download/${gatewayapi_plugin_version}/gatewayapi-plugin-linux-${node_arch}
EOF

# ---------------------------------------------------------------------------
step "Prometheus (metrics for the canary analysis)"
# Minimal setup: only the server, scraping pods annotated with prometheus.io/scrape.
helm upgrade --install prometheus oci://ghcr.io/prometheus-community/charts/prometheus \
  --version "$prometheus_chart_version" \
  --namespace prometheus --create-namespace \
  -f - <<EOF
alertmanager:
  enabled: false
kube-state-metrics:
  enabled: false
prometheus-node-exporter:
  enabled: false
prometheus-pushgateway:
  enabled: false
server:
  persistentVolume:
    enabled: false
  global:
    scrape_interval: 10s
EOF
expose prometheus prometheus-server 80 prometheus.localhost

# ---------------------------------------------------------------------------
step "Kargo"
helm upgrade --install kargo oci://ghcr.io/akuity/kargo-charts/kargo \
  --version "$kargo_chart_version" \
  --namespace kargo --create-namespace \
  -f - <<EOF
api:
  host: kargo.localhost
  adminAccount:
    passwordHash: '${kargo_admin_password_hash}'
    tokenSigningKey: '${kargo_token_signing_key}'
  # TLS is not needed behind the local Gateway.
  tls:
    enabled: false
EOF
expose kargo kargo-api 80 kargo.localhost

# ---------------------------------------------------------------------------
cat <<EOF

$(printf '\033[1;32m')All tools are installed.$(printf '\033[0m')

  Argo CD     http://argocd.localhost      admin / admin
  Kargo       http://kargo.localhost       password: admin
  Prometheus  http://prometheus.localhost

If you mapped the Gateway to another host port than 80, add it to the URLs.
EOF
