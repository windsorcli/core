#!/usr/bin/env bash
# Generate terraform/cluster/talos/versions.json: the Kubernetes versions that each Talos
# minor supports. cluster/talos reads the file in a precondition.
#
#   scripts/talos-versions.sh          regenerate the file
#   scripts/talos-versions.sh --check  verify the file matches; non-zero on drift (CI)
#
# The file has each Talos minor that contexts/_template/facets or the default of
# cluster/talos pins, and the minor before the newest pin, since a cluster can upgrade
# from it. The limits come from pkg/machinery/compatibility in the Talos source, at the
# newest pin of the minor, or at the newest pin of all for a minor with no pin.

set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

FACETS_DIR="contexts/_template/facets"
VARIABLES="terraform/cluster/talos/variables.tf"
OUT="terraform/cluster/talos/versions.json"
SOURCE="https://raw.githubusercontent.com/siderolabs/talos"
MODE="${1:-}"

case "$MODE" in
  "" | --check) ;;
  *) echo "usage: $0 [--check]" >&2; exit 2 ;;
esac

tmp=$(mktemp)
source_file=$(mktemp)
trap 'rm -f "$tmp" "$source_file"' EXIT

# pinned_versions prints each Talos version that a facet or the module default pins, one per line, oldest first.
pinned_versions() {
  {
    grep -hoE '^[[:space:]]*(talos_version: "[0-9]+\.[0-9]+\.[0-9]+"|talos_image_tag: "v[0-9]+\.[0-9]+\.[0-9]+")' "$FACETS_DIR"/*.yaml
    sed -n '/^variable "talos_version"/,/^}/p' "$VARIABLES" | grep -E '^ *default *= *"'
  } | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | sort -uV
}

# limit <Minimum|Maximum> <patch> prints the Kubernetes minor of a limit in $source_file.
# It fails when the limit has another patch, since the file holds whole minors only.
limit() {
  local value
  value=$(sed -nE "s/^var $1KubernetesVersion = semver\.MustParse\(\"([0-9.]+)\"\)$/\1/p" "$source_file")
  [[ "$value" =~ ^[0-9]+\.[0-9]+\.$2$ ]] \
    || { echo "$1KubernetesVersion is \"$value\" in the Talos source, not a version that ends in .$2" >&2; return 1; }
  printf '%s' "${value%.*}"
}

versions=$(pinned_versions || true)
[ -n "$versions" ] || { echo "no pinned Talos versions found in $FACETS_DIR or $VARIABLES" >&2; exit 1; }
newest=$(tail -n1 <<< "$versions")
newest_minor=${newest%.*}
minors=$({ cut -d. -f1,2 <<< "$versions"; echo "${newest_minor%.*}.$((${newest_minor#*.} - 1))"; } | sort -uV)

entries=""
for minor in $minors; do
  version=$(awk -v minor="$minor." 'index($0, minor) == 1 { v = $0 } END { print v }' <<< "$versions")
  version=${version:-$newest}
  package="talos${minor/./}"
  curl -fsSL --retry 3 "$SOURCE/v$version/pkg/machinery/compatibility/$package/$package.go" -o "$source_file"
  min=$(limit Minimum 0)
  max=$(limit Maximum 99)
  entries+="${entries:+,$'\n'}    \"$minor\": { \"kubernetes\": { \"min\": \"$min\", \"max\": \"$max\" } }"
done
printf '{\n  "talos": {\n%s\n  }\n}\n' "$entries" > "$tmp"

if [ "$MODE" = "--check" ]; then
  if ! diff -u "$OUT" "$tmp"; then
    echo "$OUT is out of date. Run task talos:versions." >&2
    exit 1
  fi
  echo "$OUT matches the Talos source"
  exit 0
fi

cat "$tmp" > "$OUT"
echo "wrote $OUT"
