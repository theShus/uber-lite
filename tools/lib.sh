# shellcheck shell=bash
# lib.sh: shared by the scripts in tools/. Not run on its own; each script loads it right after its `set -...` line.

# need <tool>...: stop right away, with a clear message, if a command-line tool is missing
need() {
  local t
  for t in "$@"; do
    command -v "$t" >/dev/null 2>&1 || { echo "✗ ${0##*/} needs '$t', which is not installed (see: make doctor)" >&2; exit 127; }
  done
}

# set_image <values file> <tag> <digest>: change image.tag and image.digest, and nothing else in the file.
# Not `yq -i`: that rewrites the whole file, drops its blank lines and moves its comments. yq only checks the result.
set_image() {
  local file=$1 tag=$2 digest=$3
  # only inside the image: block, which ends at the next line that isn't indented
  sed -i "/^image:/,/^[^ ]/ { s|^  tag: .*|  tag: $tag|; s|^  digest: .*|  digest: $digest|; }" "$file"
  [ "$(yq '.image.tag + "@" + .image.digest' "$file")" = "$tag@$digest" ] ||
    { echo "✗ $file: could not set image.tag and image.digest (are both lines there?)" >&2; return 1; }
}
