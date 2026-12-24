#!/usr/bin/env bash
# ui-passwords.sh <env> [--set]: print Argo CD's and Grafana's admin logins; with --set, replace both with
# one password you type (asked twice, never echoed). Output goes to your terminal only: nothing on disk, nothing in Git.
# Runs on the hub (needs kubectl and the argocd CLI). A rebuilt cluster generates new ones again: run it after `make up`.
#
#   Argo CD: its login is the bcrypt hash in argocd-secret (admin.password). Changing admin.passwordMtime
#            logs every session out. The initial secret is deleted afterwards, as Argo CD's docs advise:
#            it would only show a password that no longer works.
#   Grafana: its login comes from the grafana-admin Secret (ESO-generated, CreatedOnce), read only when
#            Grafana creates its database. The database lives in an emptyDir, so a new pod = the new password,
#            and the sidecars, which call Grafana's API with the same Secret, pick it up in the same restart.
set -euo pipefail
# shellcheck source=tools/lib.sh
source "$(git rev-parse --show-toplevel)/tools/lib.sh"; need kubectl
ENV=${1:?usage: ui-passwords.sh <env> [--set]}
MODE=${2:-}
k() { kubectl --context "$ENV" "$@"; }
b64() { printf %s "$1" | base64 -w0; }

show() {
  local argo grafana_user grafana_pw
  argo=$(k -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' 2>/dev/null | base64 -d || true)
  grafana_user=$(k -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-user}' 2>/dev/null | base64 -d || true)
  grafana_pw=$(k -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' 2>/dev/null | base64 -d || true)
  # no apostrophes inside ${...:-...}: in double quotes, bash would open a single-quoted string there
  echo "Argo CD  admin / ${argo:-(set with --set earlier: only its hash is stored, so it cannot be shown)}"
  echo "Grafana  ${grafana_user:-?} / ${grafana_pw:-(no grafana-admin Secret)}"
}

if [ "$MODE" != "--set" ]; then
  show
  exit 0
fi

read -rsp "New password for both: " pw; echo
read -rsp "Again: " pw2; echo
[ "$pw" = "$pw2" ] || { echo "passwords differ" >&2; exit 1; }
[ -n "$pw" ] || { echo "empty password" >&2; exit 1; }   # Grafana won't start its admin user without one

# Argo CD: the bcrypt hash, and a new mtime so open sessions end. argocd-server watches the Secret: no restart.
hash=$(argocd account bcrypt --password "$pw")
k -n argocd patch secret argocd-secret --type merge \
  -p "{\"data\":{\"admin.password\":\"$(b64 "$hash")\",\"admin.passwordMtime\":\"$(b64 "$(date -u +%FT%TZ)")\"}}"
k -n argocd delete secret argocd-initial-admin-secret --ignore-not-found
echo "== Argo CD: done (log in again, also argocd login on the hub)"

# Grafana: the Secret first. Base64 in the patch, so any character in the password is safe in the JSON.
k -n monitoring patch secret grafana-admin --type merge -p "{\"data\":{\"admin-password\":\"$(b64 "$pw")\"}}"

# ESO owns this Secret (creationPolicy: Owner): it treats the edit as drift and rewrites it, CreatedOnce or
# not, and with no GeneratorState kept it generates a NEW password (seen on prod, 2026-11-30). Either way,
# restart Grafana after ESO had its say, so the running Grafana always matches what the Secret holds now.
sleep 10
now=$(k -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d)

# A new pod (not rollout restart: that edits the pod template, and Argo CD's selfHeal would revert it).
k -n monitoring delete pod -l app.kubernetes.io/name=grafana --wait=false
k -n monitoring rollout status deploy/kube-prometheus-stack-grafana --timeout=180s
if [ "$now" = "$pw" ]; then
  echo "== Grafana: done"
else
  echo "✗ Grafana: ESO replaced your password with a newly generated one (Grafana now uses that):"
  echo "  Grafana  admin / $now"
  exit 1
fi
