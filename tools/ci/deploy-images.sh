#!/usr/bin/env bash
# deploy-images.sh <folder> <env>: write freshly built image versions into Git, which is what deploys them.
#   <folder>  holds image-<service>.json files from the build jobs: {"service": "...", "tag": "v1.0.124", "digest": "sha256:..."}
#   <env>     whose values files change: gitops/microservices/<service>/values-<env>.yaml
# Makes one commit on main for all of them and pushes it. main.yaml's deploy job runs this as the bot.
# Try it by hand first: DRY_RUN=1 tools/ci/deploy-images.sh <folder> prod shows the change and stops there.
set -euo pipefail
# shellcheck source=tools/lib.sh
source "$(git rev-parse --show-toplevel)/tools/lib.sh"; need git jq yq
dir=$(realpath "${1:?usage: deploy-images.sh <folder> <env>}")
env=${2:?usage: deploy-images.sh <folder> <env>}
cd "$(git rev-parse --show-toplevel)"

deployed=()
for json in "$dir"/image-*.json; do
  [ -e "$json" ] || break                    # no files at all: the pattern stays as it is
  svc=$(jq -er .service "$json"); tag=$(jq -er .tag "$json"); digest=$(jq -er .digest "$json")
  file=gitops/microservices/$svc/values-$env.yaml
  if [ ! -f "$file" ]; then echo "-- $svc: no $file, nothing to deploy"; continue; fi   # not in this environment
  set_image "$file" "$tag" "$digest"
  git add "$file"
  deployed+=("$svc $tag")
done

if git diff --cached --quiet; then echo "== nothing to deploy to $env"; exit 0; fi
git --no-pager diff --cached
if [ -n "${DRY_RUN:-}" ]; then echo "== DRY_RUN: not committed (undo: git restore --staged --worktree gitops/microservices)"; exit 0; fi

list=$(printf '%s, ' "${deployed[@]}")
git commit -q -m "deploy($env): ${list%, } [skip ci]"   # [skip ci]: this push starts no new run

# someone may have merged while the images were building: put our commit on top of theirs and try again
for try in 1 2 3; do
  if git push -q origin HEAD:main; then
    echo "== deployed to $env: ${list%, }"
    exit 0
  fi
  echo "-- push refused (try $try of 3), rebasing on the newest main"
  git pull -q --rebase origin main
done
echo "✗ could not push the deploy commit after 3 tries" >&2
exit 1
