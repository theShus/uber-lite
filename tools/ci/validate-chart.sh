#!/usr/bin/env bash
# validate-chart.sh [ENV]: unit-test the chart, then lint, render and validate every service.
# No ENV: dev, qa and prod one after another (what CI runs). With ENV: only that environment.
set -euo pipefail
# shellcheck source=tools/lib.sh
source "$(git rev-parse --show-toplevel)/tools/lib.sh"; need helm kubeconform kube-linter
cd "$(git rev-parse --show-toplevel)"
if [ $# -gt 0 ]; then envs=("$1"); else envs=(dev qa prod); fi
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
# CRD schemas (HTTPRoute, ServiceMonitor, ScaledObject...): community catalog, pinned to a commit
crds='https://raw.githubusercontent.com/datreeio/CRDs-catalog/63669a570e231d4f1f8396d229a1de512bcf0a34/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'

helm unittest charts/microservice   # once: the unit tests don't depend on the environment

for env in "${envs[@]}"; do
  mkdir -p "$out/$env"
  for dir in gitops/microservices/*/; do
    svc=$(basename "$dir")
    [ -f "$dir/values-$env.yaml" ] || continue   # not in this environment: the ApplicationSet skips it too
    files=(-f "$dir/values.yaml")
    [ -f "$dir/values-$env.yaml" ] && files+=(-f "$dir/values-$env.yaml")
    echo "== $svc ($env)"
    helm lint --strict charts/microservice "${files[@]}" >/dev/null
    helm template "$svc" charts/microservice "${files[@]}" > "$out/$env/$svc.yaml"
  done
  kubeconform -strict -summary -schema-location default -schema-location "$crds" "$out/$env"
  kube-linter lint "$out/$env"
  echo "== all services render cleanly for $env"
done
