#!/usr/bin/env bash
# promote.sh <from> <to> [service...]: open a pull request that makes <to> run exactly the images <from> runs now.
# Copies image.tag and image.digest from values-<from>.yaml to values-<to>.yaml: same bytes, nothing is rebuilt.
# Default: all services. Merging the pull request is the deploy.
# (Getting a new image into the first environment is CI's job: tools/ci/deploy-images.sh.)
set -euo pipefail
# shellcheck source=tools/lib.sh
source "$(git rev-parse --show-toplevel)/tools/lib.sh"; need git yq gh
from=${1:?usage: promote.sh <from> <to> [service...]   (qa or prod)}
to=${2:?usage: promote.sh <from> <to> [service...]   (qa or prod)}
shift 2
cd "$(git rev-parse --show-toplevel)"
for env in "$from" "$to"; do
  case $env in qa | prod) ;; *) echo "✗ '$env' is not qa or prod (dev runs local builds)" >&2; exit 1 ;; esac
done
[ "$from" != "$to" ] || { echo "✗ from and to are the same" >&2; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "✗ commit or stash your changes first" >&2; exit 1; }
services=("$@")
[ ${#services[@]} -gt 0 ] || mapfile -t services < <(ls gitops/microservices)

# The branch starts from origin/main, not from whatever is checked out: it contains only the promotion.
git fetch -q origin main
branch="promote/$from-to-$to-$(date +%Y%m%d-%H%M%S)"
git switch -q -c "$branch" origin/main

changed=()
for svc in "${services[@]}"; do
  source=gitops/microservices/$svc/values-$from.yaml target=gitops/microservices/$svc/values-$to.yaml
  if [ ! -f "$source" ] || [ ! -f "$target" ]; then continue; fi   # runs in only one of them (live-map, the simulator)
  tag=$(yq '.image.tag // ""' "$source"); digest=$(yq '.image.digest // ""' "$source")
  [ -n "$digest" ] || { echo "✗ $svc: $source has no image digest" >&2; exit 1; }
  [ "$digest" != "$(yq '.image.digest // ""' "$target")" ] || continue
  set_image "$target" "$tag" "$digest"
  changed+=("$svc ${tag:-(no tag)} ${digest:7:12}")
done

if [ ${#changed[@]} -eq 0 ]; then
  echo "== $to already runs what $from runs: nothing to promote"
  git switch -q - && git branch -q -D "$branch"
  exit 0
fi
title="deploy($to): promote ${#changed[@]} service(s) from $from"
git commit -q -am "$title"
git push -q -u origin "$branch"
gh pr create --base main --head "$branch" --title "$title" --body "$(printf -- '- %s\n' "${changed[@]}")"
git switch -q -   # back to the branch you were on
