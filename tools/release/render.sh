#!/usr/bin/env bash
# render.sh [SERVICE|root|all] [ENV|all]: write what Argo CD would apply, as plain YAML, into rendered/<env>/.
#   rendered/<env>/<service>/   one file per chart template (deployment.yaml, hpa.yaml, ...)
#   rendered/<env>/_root/       the root app: the Applications Argo CD creates for that cluster
# Same values files and the same per-cluster parameters Argo CD uses. rendered/ is committed: it's the readable
# example to discuss. CI renders again and fails if rendered/ doesn't match. Default: everything.
set -euo pipefail
# shellcheck source=tools/lib.sh
source "$(git rev-parse --show-toplevel)/tools/lib.sh"; need helm
cd "$(git rev-parse --show-toplevel)"
what=${1:-all}
env_arg=${2:-all}
case $what in
  all)  mapfile -t services < <(ls gitops/microservices); root=true ;;
  root) services=(); root=true ;;
  *)    services=("$what"); root=false ;;
esac
if [ "$env_arg" = all ]; then envs=(dev qa prod); else envs=("$env_arg"); fi

# The image version is left out on purpose: it changes with every deploy and lives in values-<env>.yaml.
# qa/prod get a fake tag and digest (64 zeros: the chart schema wants the sha256 shape), dev keeps its tag "dev".
fake_tag=v0.0.0
fake_digest="sha256:$(printf '0%.0s' {1..64})"

# helm --output-dir writes <dir>/<chart>/templates/<file>.yaml: move that folder to $2 and tidy the files
place() {
  rm -rf "$2"
  mkdir -p "$(dirname "$2")"
  mv "$1"/*/templates "$2"
  rm -rf "$1"
  for f in "$2"/*.yaml; do
    # a template whose condition is off still leaves its comment header: no object, no file
    if ! grep -q '^kind:' "$f"; then rm "$f"; continue; fi
    # the same text the pre-commit fixers would leave: no trailing spaces, one newline at the end
    sed -i 's/[[:space:]]*$//' "$f"
    content=$(<"$f")
    printf '%s\n' "$content" > "$f"
  done
}

for env in "${envs[@]}"; do
  # what gitops/bootstrap/microservices/applicationset.yaml adds per cluster (labels and annotations from Terraform)
  case $env in
    dev)  prefix="";                      tracing=false; pool="";      tag=dev;       digest="" ;;
    qa)   prefix="<registry>/uber-lite/"; tracing=false; pool=workers; tag=$fake_tag; digest=$fake_digest ;;
    prod) prefix="<registry>/uber-lite/"; tracing=true;  pool=workers; tag=$fake_tag; digest=$fake_digest ;;
    *) echo "✗ env is dev, qa, prod or all, not '$env'" >&2; exit 1 ;;
  esac

  for svc in "${services[@]}"; do
    dir=gitops/microservices/$svc
    [ -d "$dir" ] || { echo "✗ no service '$svc' in gitops/microservices" >&2; exit 1; }
    [ -f "$dir/values-$env.yaml" ] || continue   # not in this environment: the ApplicationSet skips it too
    files=(-f "$dir/values.yaml")
    [ -f "$dir/values-$env.yaml" ] && files+=(-f "$dir/values-$env.yaml")
    tmp=$(mktemp -d)
    helm template "$svc" charts/microservice --namespace uber-lite "${files[@]}" \
      --set-string image.repository="$prefix$svc" \
      --set-string image.tag="$tag" --set-string image.digest="$digest" \
      --set tracing.enabled="$tracing" \
      --set-string nodePool="$pool" \
      --output-dir "$tmp" >/dev/null
    place "$tmp" "rendered/$env/$svc"
  done

  if [ "$root" = true ]; then
    # dev: values-dev.yaml. qa/prod: what infra/terraform/argocd passes in (valuesObject),
    # with placeholders for anything that holds an AWS ID or comes from Terraform state
    if [ "$env" = dev ]; then
      args=(-f gitops/bootstrap/root/values-dev.yaml --set revision=dev)   # as gitops/bootstrap/dev/root.yaml
    else
      args=(--set env="$env" --set-string cluster.name="ul-$env"
        --set-string cluster.vpcId='<vpc-id>' --set-string cluster.publicZoneId='<public-zone-id>' --set-string cluster.dbMasterSecretArn='<db-master-secret-arn>')
      if [ "$env" = prod ]; then
        args+=(--set home=true --set-string cluster.logsBucket='<loki-bucket>' --set-string cluster.tracesBucket='<tempo-bucket>')
      else
        args+=(--set home=false --set-string destination="<$env-cluster-api-endpoint>")
      fi
    fi
    tmp=$(mktemp -d)
    helm template root gitops/bootstrap/root --namespace argocd "${args[@]}" --output-dir "$tmp" >/dev/null
    place "$tmp" "rendered/$env/_root"
  fi
done
echo "== rendered/: ${envs[*]} · ${#services[@]} service(s)$([ "$root" = true ] && echo ' + root app')"
