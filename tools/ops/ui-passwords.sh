#!/usr/bin/env bash
# ui-passwords.sh <dev|prod> [--set]: print the admin logins of Argo CD and Grafana; with --set, choose the password.
#   prod  one password for both, kept in Parameter Store, so it survives make down. --set is needed once, ever:
#         External Secrets puts it into every new cluster. A running cluster keeps the one it started with.
#   dev   kind is never rebuilt: --set changes Argo CD's in the cluster. Grafana's is in Git (dev-admin).
# The password is typed (twice, never shown): not in Git, not in the shell history, not in `ps`.
set -euo pipefail
# shellcheck source=tools/lib.sh
source "$(git rev-parse --show-toplevel)/tools/lib.sh"; need kubectl jq
ENV=${1:?usage: ui-passwords.sh <dev|prod> [--set]}
MODE=${2:-}
PARAM=/uber-lite/prod/ui/admin-password
REGION=eu-central-1
case $ENV in dev) ;; prod) need aws ;; *) echo "✗ dev or prod, not '$ENV'" >&2; exit 1 ;; esac
k() { kubectl --context "$ENV" "$@"; }

if [ "$MODE" != "--set" ]; then
  if [ "$ENV" = prod ]; then
    pw=$(aws ssm get-parameter --name "$PARAM" --with-decryption --region "$REGION" --query Parameter.Value --output text)
    echo "Argo CD and Grafana  admin / $pw"
  else
    argo=$(k -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' 2>/dev/null | base64 -d || true)
    echo "Argo CD  admin / ${argo:-(set with --set earlier: only its hash is stored, so it cannot be shown)}"
    echo "Grafana  admin / $(k -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d)"
  fi
  exit 0
fi

read -rsp "New password: " pw; echo
read -rsp "Again: " pw2; echo
[ "$pw" = "$pw2" ] || { echo "✗ the passwords differ" >&2; exit 1; }
[ -n "$pw" ] || { echo "✗ empty password" >&2; exit 1; }
[ "$(printf %s "$pw" | wc -c)" -le 72 ] || { echo "✗ longer than 72 bytes: bcrypt can't hash it" >&2; exit 1; }

if [ "$ENV" = prod ]; then
  # through stdin: a command's arguments are visible to every user of this machine
  printf %s "$pw" | aws ssm put-parameter --region "$REGION" --name "$PARAM" --type SecureString --overwrite \
    --value file:///dev/stdin >/dev/null
  echo "== saved in Parameter Store ($PARAM): the next make up uses it"
else
  need argocd
  # Argo CD keeps a bcrypt hash; a new mtime logs open sessions out. argocd-server watches the Secret: no restart.
  hash=$(argocd account bcrypt --password "$pw")
  HASH=$hash jq -n '{stringData: {"admin.password": env.HASH, "admin.passwordMtime": (now | todate)}}' |
    k -n argocd patch secret argocd-secret --type merge --patch-file /dev/stdin
  k -n argocd delete secret argocd-initial-admin-secret --ignore-not-found   # it would show the old password
  echo "== Argo CD on dev: done (log in again, also argocd login on the hub)"
fi
