#!/usr/bin/env bash
# check-rules.sh  Every alerting rule and the Alertmanager config, checked offline (19.5):
#   1. the platform rules in gitops/platform/monitoring/resources/base: promtool check, then their unit tests
#   2. the chart's SLO rules, rendered for a test service: promtool check, then their unit tests
#   3. every service's rules, as each environment renders them: promtool check
#   4. the Alertmanager config: amtool check-config, then every route in tests/alert-routes.txt
# This replaces the operator's admission webhook, which 19.2 turned off.
set -euo pipefail
# shellcheck source=tools/lib.sh
source "$(git rev-parse --show-toplevel)/tools/lib.sh"; need helm yq promtool amtool
root=$(git rev-parse --show-toplevel); cd "$root"
out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
mon=gitops/platform/monitoring
stack=gitops/platform/monitoring/values.yaml   # alertmanager.config lives here
slo=charts/microservice/tests/promtool

echo "== platform rules"
for f in "$mon"/resources/base/*-rules.yaml; do
  yq '.spec' "$f" > "$mon/tests/$(basename "$f" -rules.yaml).rules.yaml"   # red-rules.yaml → red.rules.yaml
done
promtool check rules --lint=all "$mon"/tests/*.rules.yaml
if compgen -G "$mon/tests/*.test.yaml" >/dev/null; then
  promtool test rules "$mon"/tests/*.test.yaml
else
  echo "WARNING: no unit tests in $mon/tests (red-rules.test.yaml 19.3, fleet-rules.test.yaml 19.4)"
fi

echo "== the chart's SLO rules"
helm template example charts/microservice -f "$slo/values.yaml" -s templates/prometheusrule.yaml |
  yq '.spec' > "$slo/slo.rules.yaml"
promtool check rules --lint=all "$slo/slo.rules.yaml"
promtool test rules "$slo/slo.test.yaml"

echo "== every service's rules"
for dir in gitops/microservices/*/; do
  svc=$(basename "$dir")
  for env in dev qa prod; do
    files=(-f "$dir/values.yaml")
    [ -f "$dir/values-$env.yaml" ] && files+=(-f "$dir/values-$env.yaml")
    helm template "$svc" charts/microservice "${files[@]}" |
      yq 'select(.kind == "PrometheusRule") | .spec' > "$out/$svc-$env.rules.yaml"
    [ -s "$out/$svc-$env.rules.yaml" ] || rm "$out/$svc-$env.rules.yaml"
  done
done
if compgen -G "$out/*.rules.yaml" >/dev/null; then
  promtool check rules --lint=all "$out"/*.rules.yaml
fi

echo "== Alertmanager"
yq '.alertmanager.config' "$stack" > "$out/alertmanager.yaml"
amtool check-config "$out/alertmanager.yaml"
grep -v '^#' "$mon/tests/alert-routes.txt" | while read -r want labels; do
  [ -n "$want" ] || continue
  # $labels unquoted on purpose: one argument per label
  # shellcheck disable=SC2086
  if ! amtool config routes test --config.file="$out/alertmanager.yaml" --verify.receivers="$want" $labels >/dev/null; then
    echo "FAIL: {$labels} should reach $want, but reaches $(amtool config routes test --config.file="$out/alertmanager.yaml" $labels)"
    exit 1
  fi
  echo "ok  $want <- $labels"
done
echo "== every rule and route checks out"
