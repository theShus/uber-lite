#!/usr/bin/env bash
# Start the traffic simulator as a Job (19.8).
#   api       through Cloudflare -> tunnel -> Kong -> the services, like a real client (prod only)
#   internal  straight to the rider-api / driver-api Services, inside the cluster (dev or prod)
#   stop      delete both Jobs
#
# usage: tools/ops/sim.sh <api|internal|stop> [minutes, default 5] [extra simulator flags...]
#   tools/ops/sim.sh api 10
#   tools/ops/sim.sh internal 3 --riders 40 --rush-hour      (a later flag wins over the Job file's)
#   ENV=dev tools/ops/sim.sh internal 2
#   make sim-api MIN=10    make sim-internal    make sim-stop
set -euo pipefail
# shellcheck source=tools/lib.sh
source "$(git rev-parse --show-toplevel)/tools/lib.sh"; need kubectl
cd "$(git rev-parse --show-toplevel)"

ENV=${ENV:-prod}
MODE=${1:-}
MIN=${2:-5}
shift 2 2>/dev/null || shift $#
K=(kubectl --context "$ENV" -n uber-lite)

usage() { sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }

case $MODE in
  api)      JOB=simulator-tunnel; FILE=gitops/jobs/simulator/job-tunnel.yaml ;;
  internal) JOB=simulator;        FILE=gitops/jobs/simulator/job.yaml ;;
  stop)     "${K[@]}" delete job simulator simulator-tunnel --ignore-not-found; exit 0 ;;
  *)        usage ;;
esac
[[ $MIN =~ ^[0-9]+$ && $MIN -gt 0 ]] || { echo "minutes must be a positive whole number, got '$MIN'" >&2; exit 1; }
if [[ $MODE == api && $ENV != prod ]]; then
  echo "api mode goes through the Cloudflare tunnel, which only prod has (ENV=$ENV)" >&2; exit 1
fi

# dev runs the image kind already has (simulator:dev); EKS pulls the newest CI build from ECR
IMAGE=simulator:dev
if [[ $ENV != dev ]]; then
  REPO=$(aws ecr describe-repositories --repository-names uber-lite/simulator \
    --query 'repositories[0].repositoryUri' --output text)
  DIGEST=$(aws ecr describe-images --repository-name uber-lite/simulator --output json |
    jq -r '[.imageDetails[] | select(any(.imageTags[]?; startswith("sha-")))] | sort_by(.imagePushedAt) | last | .imageDigest')
  [[ $DIGEST == sha256:* ]] || { echo "no sha-* image in ECR uber-lite/simulator" >&2; exit 1; }
  IMAGE=$REPO@$DIGEST
fi

# extra flags go after the Job file's args: argparse keeps the last value of a repeated flag
EXTRA=""
for arg in "$@"; do EXTRA+=", \"$arg\""; done

"${K[@]}" delete job "$JOB" --ignore-not-found --wait=true >/dev/null
sed -e "s|^\( *\)image: simulator:dev|\1image: $IMAGE|" \
    -e "s|\"--duration\", \"5m\"\]|\"--duration\", \"${MIN}m\"$EXTRA]|" "$FILE" \
  | "${K[@]}" apply -f -

echo
echo "simulator ($MODE) running for ${MIN} min on $ENV"
echo "  logs:    kubectl --context $ENV -n uber-lite logs -f job/$JOB"
echo "  stop:    tools/ops/sim.sh stop        (or: make sim-stop)"
echo "  Grafana: Explore -> Tempo -> Search -> Service Name = $([[ $MODE == api ]] && echo kong || echo rider-api)"
