#!/usr/bin/env bash
# Fail when signers.yaml does not match the image inventory.
#
#   scripts/signers.sh             read the inventory from `windsor show artifacts --all`
#   scripts/signers.sh <inventory> read the inventory from a file in the same format

set -euo pipefail

SIGNERS="signers.yaml"
inventory=""
[ $# -eq 0 ] || inventory=$(cat "$1")

cd "$(dirname "$0")/.."
[ -n "$inventory" ] || inventory=$(windsor show artifacts --all -o yaml)

images=$(yq -o=json '.' - <<<"$inventory" | jq '[.artifacts[]? | select(.kind == "image") | .reference] | unique')
count=$(jq 'length' <<<"$images")
[ "$count" -gt 0 ] || { echo "error: the inventory has no images" >&2; exit 1; }

# shellcheck disable=SC2016
errors=$(yq -o=json '.' "$SIGNERS" | jq -r --argjson images "$images" '
  def covers($image): .prefix as $p | if $p | endswith("/") then $image | startswith($p) else $image == $p end;
  def methods: [has("identity"), has("identityRegexp"), has("key"), .signed == false] | map(select(.)) | length;
  .signers as $signers
  | ($signers[]
      | select(methods != 1)
      | "\(.prefix): set exactly one of identity, identityRegexp, key, or signed: false"),
    ($signers[]
      | select((has("identity") or has("identityRegexp")) != has("issuer"))
      | "\(.prefix): identity and identityRegexp need issuer, and other entries must not have it"),
    ($signers | group_by(.prefix)[] | select(length > 1) | "\(.[0].prefix): duplicate prefix"),
    ($images[] as $image
      | select(any($signers[]; covers($image)) | not)
      | "\($image): no prefix in signers.yaml matches this image"),
    ($images
      | map(. as $image | [$signers[] | select(covers($image)) | .prefix] | max_by(length))
      | unique as $used
      | $signers[] | select(.prefix | IN($used[]) | not)
      | "\(.prefix): no image in the inventory uses this prefix")
')

if [ -n "$errors" ]; then
  while IFS= read -r line; do echo "error: $line" >&2; done <<<"$errors"
  exit 1
fi
echo "signers.yaml covers the $count image repositories in the inventory"
