#!/usr/bin/env bash
# dev-images.sh [service...]: build dev images and load them into kind (all services by default).
set -euo pipefail
# shellcheck source=tools/lib.sh
source "$(git rev-parse --show-toplevel)/tools/lib.sh"; need docker kind

cd "$(git rev-parse --show-toplevel)"

if [ $# -gt 0 ]; then
  services=("$@")
else
  services=(apps/*/)                 # apps/rider-api/ ...
  services=("${services[@]#apps/}")  # drop "apps/"
  services=("${services[@]%/}")      # drop the last "/"
fi

for svc in "${services[@]}"; do
  echo "== $svc"
  docker build -q -t "$svc:dev" "apps/$svc" >/dev/null
  kind load docker-image "$svc:dev" --name dev >/dev/null
  echo "$svc:dev built and loaded"
done
