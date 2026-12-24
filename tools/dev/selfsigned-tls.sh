#!/usr/bin/env bash
# selfsigned-tls.sh <env> [--force]: a self-signed wildcard certificate for the Gateway's https listener
# (TLS Secret in namespace kong). dev has no cert-manager, so this is dev's certificate for good.
# Valid 365 days. A Secret that is still valid for 7 more days is kept; an expiring one, or --force, is replaced.
# Needs: kubectl, openssl.
set -euo pipefail
# shellcheck source=tools/lib.sh
source "$(git rev-parse --show-toplevel)/tools/lib.sh"; need kubectl openssl
ENV=${1:?usage: selfsigned-tls.sh <dev|qa|prod> [--force]}
FORCE=${2:-}
case "$ENV" in
  dev)     ZONE=dev.uberlite.xyz SECRET=dev-wildcard-tls ;;
  qa|prod) ZONE=aws.uberlite.xyz SECRET=aws-wildcard-tls ;;   # prod normally gets its certificate from cert-manager
  *) echo "unknown env '$ENV'"; exit 1 ;;
esac
k() { kubectl --context "$ENV" "$@"; }

if crt=$(k -n kong get secret "$SECRET" -o jsonpath='{.data.tls\.crt}' 2>/dev/null) && [ -n "$crt" ]; then
  if [ "$FORCE" != "--force" ] && base64 -d <<<"$crt" | openssl x509 -noout -checkend 604800 >/dev/null; then
    echo "== $SECRET in kong is valid for more than 7 days: kept"; exit 0
  fi
  echo "== $SECRET in kong expires within 7 days (or --force): replacing it"
  k -n kong delete secret "$SECRET"
fi

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT        # the private key never outlives the script
openssl req -x509 -newkey rsa:2048 -nodes -days 365 -subj "/CN=*.$ZONE" \
  -addext "subjectAltName=DNS:*.$ZONE" -keyout "$tmp/tls.key" -out "$tmp/tls.crt" 2>/dev/null
openssl x509 -in "$tmp/tls.crt" -noout -subject -enddate
k -n kong create secret tls "$SECRET" --cert "$tmp/tls.crt" --key "$tmp/tls.key"
