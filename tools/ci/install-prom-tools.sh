#!/usr/bin/env bash
set -euo pipefail
PROMETHEUS_VERSION=3.15.0
PROMETHEUS_SHA256=2a542df32eac02ee17b9d844fb2aa1de00dafa5476579ba8a3ba862e9d572ea0
ALERTMANAGER_VERSION=0.34.1
ALERTMANAGER_SHA256=265b9d1e55ef0d5306a436018af6d2b686c2ce051f03d968f7464ecb1372a7e8

bin="${RUNNER_TEMP:-/tmp}/bin"; mkdir -p "$bin"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

get() {
  local dir="$1-$2.linux-amd64"
  curl -fsSL -o "$tmp/$dir.tar.gz" "https://github.com/prometheus/$1/releases/download/v$2/$dir.tar.gz"
  echo "$3  $tmp/$dir.tar.gz" | sha256sum -c --quiet -
  tar -xzf "$tmp/$dir.tar.gz" -C "$bin" --strip-components=1 "$dir/$4"
}
get prometheus "$PROMETHEUS_VERSION" "$PROMETHEUS_SHA256" promtool
get alertmanager "$ALERTMANAGER_VERSION" "$ALERTMANAGER_SHA256" amtool
echo "$bin" >> "${GITHUB_PATH:-/dev/null}"
"$bin/promtool" --version | head -1 && "$bin/amtool" --version | head -1
