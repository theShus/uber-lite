#!/usr/bin/env bash
# doctor.sh: is this machine ready for uber-lite? Tools, the Terraform backend file, who you are in AWS,
# which kube contexts exist. Read-only. Exits 1 if something required is missing.
# No "set -e" on purpose: a failed check is reported, and the script goes on to the next one.
set -uo pipefail
cd "$(git rev-parse --show-toplevel)" || exit 1
fail=0
ok()   { printf '  ✓ %s\n' "$*"; }
bad()  { printf '  ✗ %s\n' "$*"; fail=1; }
warn() { printf '  ! %s\n' "$*"; }

echo "== tools"
for t in terraform aws kubectl helm yq jq gh; do
  if command -v "$t" >/dev/null; then ok "$t"; else bad "$t is not installed"; fi
done
for t in kind docker shellcheck; do   # only for the dev cluster and make lint-sh
  if command -v "$t" >/dev/null; then ok "$t"; else warn "$t is not installed (make dev-up / lint-sh need it)"; fi
done

echo "== files"
if [ -f infra/terraform/backend.hcl ]; then
  ok "infra/terraform/backend.hcl"
else
  bad "infra/terraform/backend.hcl is missing (it names the state bucket and is never committed)"
fi

echo "== AWS"
if arn=$(aws sts get-caller-identity --query Arn --output text 2>/dev/null); then
  ok "$arn"
else
  warn "not logged in: run 'aws login' (only AWS days need it)"
fi

echo "== kube contexts"
contexts=$(kubectl config get-contexts -o name 2>/dev/null | paste -sd ' ')
if [ -n "$contexts" ]; then ok "$contexts"; else warn "none yet"; fi

if [ "$fail" -eq 0 ]; then echo "== ready"; else echo "== not ready: fix the ✗ lines"; exit 1; fi
