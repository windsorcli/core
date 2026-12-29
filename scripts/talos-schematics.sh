#!/usr/bin/env bash
# Register every schematic the facets can compute with the Talos Image Factory.
#
#   scripts/talos-schematics.sh          send each schematic and compare the returned ID with its SHA-256
#   scripts/talos-schematics.sh --list   print the ID and the YAML of each schematic, with no request
#
# The Image Factory returns 404 for an installer whose schematic no client has sent.

set -euo pipefail

FACTORY="https://factory.talos.dev/schematics"
MODE="${1:-}"

cd "$(dirname "$0")/.."

FACETS_DIR="contexts/_template/facets"
CONFIG="$FACETS_DIR/config-talos.yaml"

# config <file> <name> -> the value of a config entry as JSON, or null
config() {
  NAME="$2" yq -o=json -I=0 '[.config[]? | select(.name == strenv(NAME)) | .value][0]' "$1"
}

boards=$(config "$CONFIG" metal_overlays)
storage=$(config "$CONFIG" talos_common | jq -c '.csi_extensions')
gpu=$(config "$CONFIG" talos_devices | jq -c '.extensions')
bases=$(for facet in "$FACETS_DIR"/platform-*.yaml; do config "$facet" talos_base; done | jq -sc 'map(select(. != null))')

for value in "$boards" "$storage" "$gpu" "$bases"; do
  [ "$(jq 'length' <<<"$value")" -gt 0 ] || { echo "error: no Talos extension data in $FACETS_DIR" >&2; exit 1; }
done

# Each schematic as a JSON string, with no GPU extensions for a board.
# Holds each extension list in facet order and sorted, because the order changes the ID.
schematics=$(jq -nc --argjson boards "$boards" --argjson storage "$storage" --argjson gpu "$gpu" --argjson bases "$bases" '
  def dedupe: reduce .[] as $item ([]; if index([$item]) then . else . + [$item] end);
  def lines($indent): map($indent + "- " + . + "\n") | add // "";
  def schematic($board; $args; $extensions):
    (if $board then "overlay:\n    image: \($board.value)\n    name: \($board.key)\n" else "" end)
    + if ($args + $extensions | length) == 0 then "customization: {}\n" else
        "customization:\n"
        + (if ($args | length) > 0 then "    extraKernelArgs:\n" + ($args | lines("        ")) else "" end)
        + (if ($extensions | length) > 0 then
            "    systemExtensions:\n        officialExtensions:\n" + ($extensions | lines("            "))
          else "" end)
      end;
  def orders: if length < 2 then [.] else [range(length) as $i | (.[:$i] + .[$i + 1:] | orders[]) as $rest | [.[$i]] + $rest] end;
  def subsets: reduce .[] as $item ([[]]; . + map(. + [$item]));

  ([[]] + [$storage[]]) as $storage_lists
  | ($gpu | keys | subsets | map(orders[]) | map(map($gpu[.]) | add // [])) as $gpu_lists
  | [ ($boards | to_entries[]) as $board | $storage_lists[] as $s | schematic($board; []; $s) ]
    + [ ([{}] + $bases)[] as $base | $storage_lists[] as $s | $gpu_lists[] as $g
        | (($base.extensions // []) + $s + $g | dedupe) as $extensions
        | ($extensions, ($extensions | sort))
        | schematic(null; $base.kernel_args // []; .) ]
  | unique[]')

# id <schematic JSON string> -> the SHA-256 of the schematic YAML
id() {
  jq -j '.' <<<"$1" | shasum -a 256 | cut -d' ' -f1
}

# register <schematic JSON string>... -> fail when the service returns a different ID
register() {
  local schematic expected actual
  for schematic in "$@"; do
    expected=$(id "$schematic")
    actual=$(jq -j '.' <<<"$schematic" \
      | curl -fsS --retry 5 --retry-all-errors --max-time 30 --data-binary @- "$FACTORY" | jq -r '.id')
    [ "$actual" = "$expected" ] || { echo "error: the Image Factory returned $actual for schematic $expected" >&2; return 1; }
  done
}

count=$(wc -l <<<"$schematics" | tr -d ' ')

if [ "$MODE" = "--list" ]; then
  while IFS= read -r schematic; do
    echo "# $(id "$schematic")"
    jq -j '.' <<<"$schematic"
    echo "---"
  done <<<"$schematics"
  exit 0
fi

export FACTORY
export -f id register
# shellcheck disable=SC2016
tr '\n' '\0' <<<"$schematics" | xargs -0 -n 4 -P 8 bash -euo pipefail -c 'register "$@"' _
echo "registered $count schematics"
