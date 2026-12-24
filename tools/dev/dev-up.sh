#!/usr/bin/env bash
# dev-up.sh [--reset]: build the dev environment on the hub from zero, or finish/repair one that exists.
#   kind cluster → metrics-server → images → Argo CD → root-dev → TLS + DB secrets → wait until all green
# Every step is safe to run twice. --reset deletes the kind cluster first: everything inside it is lost.
set -euo pipefail
# shellcheck source=tools/lib.sh
source "$(git rev-parse --show-toplevel)/tools/lib.sh"; need docker kind kubectl helm
cd "$(git rev-parse --show-toplevel)"
CTX=dev
METRICS_SERVER_VERSION=v0.9.0   # check https://github.com/kubernetes-sigs/metrics-server/releases
# the same Argo CD chart Terraform installs on prod: one place to bump it (infra/terraform/argocd/variables.tf)
ARGOCD_CHART=$(awk '/variable "argocd_chart_version"/ {f=1} f && /default/ {gsub(/"/, "", $3); print $3; exit}' \
  infra/terraform/argocd/variables.tf)
k() { kubectl --context "$CTX" "$@"; }
step() { printf '\n== %s\n' "$*"; }
cluster_exists() { kind get clusters 2>/dev/null | grep -qx dev; }

if [ "${1:-}" = "--reset" ] && cluster_exists; then
  step "deleting the kind cluster (--reset)"
  kind delete cluster --name dev
  kubectl config delete-context "$CTX" >/dev/null 2>&1 || true
fi

step "1/7 kind cluster"
if cluster_exists; then echo "already exists"; else kind create cluster --config infra/kind/kind-dev.yaml; fi
# kind names the context "kind-dev": rename it to "dev", like qa and prod
if kubectl config get-contexts -o name | grep -qx kind-dev; then
  kubectl config delete-context "$CTX" >/dev/null 2>&1 || true
  kubectl config rename-context kind-dev "$CTX" >/dev/null
fi
# apiServerAddress 0.0.0.0 makes kind write https://0.0.0.0:6443 into the kubeconfig: use loopback on the hub
kubectl config set-cluster kind-dev --server=https://127.0.0.1:6443 >/dev/null

step "2/7 metrics-server $METRICS_SERVER_VERSION"
k apply -f "https://github.com/kubernetes-sigs/metrics-server/releases/download/$METRICS_SERVER_VERSION/components.yaml" >/dev/null
# kind's kubelets serve self-signed certificates, so metrics-server must skip checking them. Lab only.
if ! k -n kube-system get deploy metrics-server -o jsonpath='{.spec.template.spec.containers[0].args}' | grep -q kubelet-insecure-tls; then
  k -n kube-system patch deployment metrics-server --type=json \
    -p '[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]' >/dev/null
fi

step "3/7 images: build and load into kind"
bash tools/dev/dev-images.sh

step "4/7 Argo CD (chart $ARGOCD_CHART)"
helm --kube-context "$CTX" upgrade --install argocd argo-cd --repo https://argoproj.github.io/argo-helm \
  --version "$ARGOCD_CHART" --namespace argocd --create-namespace \
  -f gitops/bootstrap/argocd/values.yaml -f gitops/bootstrap/argocd/values-dev.yaml --wait --timeout 10m

step "5/7 root-dev, the app of apps"
k apply -f gitops/bootstrap/dev/root.yaml

# the namespaces component (wave 0) creates kong, data and uber-lite; the scripts below need them first
step "6/7 TLS certificate and database secrets"
k wait --for=create namespace/kong --timeout=15m
bash tools/dev/selfsigned-tls.sh "$CTX"
k wait --for=create namespace/data namespace/uber-lite --timeout=15m
bash tools/dev/dev-secrets.sh "$CTX"

step "7/7 waiting until every Application is Synced and Healthy"
bash tools/ops/argocd-wait.sh "$CTX" 30

step "dev is up. Logins for Argo CD and Grafana: tools/ops/ui-passwords.sh dev"
