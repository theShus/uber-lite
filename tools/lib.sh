# shellcheck shell=bash
# lib.sh: shared by the scripts in tools/. Not run on its own; each script loads it right after its `set -...` line.

# need <tool>...: stop right away, with a clear message, if a command-line tool is missing
need() {
  local t
  for t in "$@"; do
    command -v "$t" >/dev/null 2>&1 || { echo "✗ ${0##*/} needs '$t', which is not installed (see: make doctor)" >&2; exit 127; }
  done
}
