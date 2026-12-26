#!/usr/bin/env bash
# Fail when a kustomize component list is wrong in the order the facets declare.
#
# Builds the Windsor CLI without its component sort, renders each blueprint test case that expects
# no error, and fails a component list that does not build or has a patch that changes nothing.
# A list MUST also build in sorted order.

set -euo pipefail

cli_repo="${CLI_REPO:-https://github.com/windsorcli/cli.git}"
# renovate: datasource=github-releases depName=windsorcli/cli
cli_ref="${CLI_REF:-v0.10.3}"
root="$(pwd)"
template="$root/contexts/_template"

work=$(mktemp -d)
build_dir=$(mktemp -d "$root/kustomize/.component-order.XXXXXX")
trap 'rm -rf "$work" "$build_dir"' EXIT

git clone -q --depth 1 --branch "$cli_ref" "$cli_repo" "$work/cli"
sed '/slices\.Sort(existing\.Components)/d' "$work/cli/api/v1alpha1/blueprint_merge.go" >"$work/merge.go"
cp "$work/merge.go" "$work/cli/api/v1alpha1/blueprint_merge.go"
(cd "$work/cli" && GOTOOLCHAIN=auto go build -o "$work/windsor" ./cmd/windsor)

# Trust list in a temporary HOME.
mkdir -p "$work/home/.config/windsor"
{ echo "$work"; (cd "$work" && pwd -P); } >"$work/home/.config/windsor/.trusted"

render() {
  HOME="$work/home" WINDSOR_PROJECT_ROOT="$1" "$work/windsor" show blueprint --json -c "$2"
}

# Fail unless the built CLI keeps the declared order.
canary="$work/canary"
mkdir -p "$canary/contexts/_template/facets" "$canary/contexts/order"
cp "$root/windsor.yaml" "$canary/"
cp "$template/metadata.yaml" "$canary/contexts/_template/"
printf 'id: order\n' >"$canary/contexts/order/values.yaml"
for name in first second; do
  component=$([ "$name" = first ] && echo z || echo a)
  cat >"$canary/contexts/_template/facets/$name.yaml" <<EOF
kind: Facet
apiVersion: blueprints.windsorcli.dev/v1alpha1
metadata:
  name: $name
flux:
  - name: canary
    install:
      components:
        - $component
EOF
done
got=$(cd "$canary" && render "$canary" order | jq -c '.FluxSystems[0].Install.Components')
if [ "$got" != '["z","a"]' ]; then
  echo "error: the built CLI does not keep the declared component order, got $got" >&2
  exit 1
fi

project="$work/project"
mkdir -p "$project/contexts" "$work/out"
cp "$root/windsor.yaml" "$project/"
cp -R "$template" "$project/contexts/_template"

yq -o=json -I=0 'explode(.) | .cases[] | select(.expectError != true) | {"values": .values, "env": .env}' \
  "$template"/tests/*.test.yaml | jq -c 'select(.values != null)' | sort -u >"$work/cases.jsonl"
count=0
while IFS= read -r case; do
  count=$((count + 1))
  mkdir "$project/contexts/case$count"
  jq -c '.values' <<<"$case" >"$project/contexts/case$count/values.yaml"
  jq -r '.env // {} | to_entries[] | "\(.key)=\(.value)"' <<<"$case" >"$work/out/$count.env"
done <"$work/cases.jsonl"

export -f render
export work project
# shellcheck disable=SC2016
seq "$count" | xargs -P8 -I{} bash -c \
  'cd "$project" && while IFS= read -r pair; do export "$pair"; done <"$work/out/{}.env" &&
  render "$project" case{} >"$work/out/{}.json" 2>"$work/out/{}.log" || rm "$work/out/{}.json"'

rendered=$(find "$work/out" -name '*.json' | wc -l | tr -d ' ')
if [ "$rendered" -ne "$count" ]; then
  for ((i = 1; i <= count; i++)); do
    [ -f "$work/out/$i.json" ] && continue
    echo "error: test case does not render: $(cat "$project/contexts/case$i/values.yaml")" >&2
    tail -n 3 "$work/out/$i.log" >&2
  done
  echo "error: $rendered of $count test cases render" >&2
  exit 1
fi

# Rows of: kustomize path<TAB>components as a JSON list.
jq -r '
  (.FluxSystems[]? | (if (.Path // "") != "" then .Path else .Name end) as $base
    | ((.Install // empty) | [$base + "/install", .Components]),
      (.Resources[]? | [$base + "/resources", .Components])),
  (.Kustomizations[]? | [(if (.Path // "") != "" then .Path else .Name end), .Components])
  | select((.[1] // []) | length > 0)
  | [.[0], (.[1] | tojson)] | @tsv
' "$work"/out/*.json | sort -u >"$work/lists.tsv"

# Write the build output of list $2 under kustomize path $1, using directory $3.
build() {
  local file="$root/kustomize/$1/kustomization.yaml" kind=""
  if [ -f "$file" ]; then kind=$(yq '.kind' "$file"); fi
  {
    printf 'apiVersion: kustomize.config.k8s.io/v1beta1\nkind: Kustomization\n'
    if [ -n "$kind" ] && [ "$kind" != Component ]; then printf 'resources:\n  - ../../%s\n' "$1"; fi
    printf 'components:\n'
    if [ "$kind" = Component ]; then printf '  - ../../%s\n' "$1"; fi
    jq -r --arg path "$1" '.[] | "  - ../../\($path)/\(.)"' <<<"$2"
  } >"$3/kustomization.yaml"
  kustomize build "$3" 2>&1
}

# Print one error line per failure in the list on line $1 of lists.tsv.
check() {
  local path components sorted full component full_sorted i dir="$build_dir/$1"
  IFS=$'\t' read -r path components < <(sed -n "$1p" "$work/lists.tsv")
  mkdir "$dir"
  if ! full=$(build "$path" "$components" "$dir"); then
    echo "error: $path $components: ${full%%$'\n'*}"
    return
  fi
  sorted=$(jq -c 'sort' <<<"$components")
  if [ "$sorted" != "$components" ] && ! full_sorted=$(build "$path" "$sorted" "$dir"); then
    echo "error: $path $sorted: ${full_sorted%%$'\n'*}"
  fi
  for ((i = 0; i < $(jq length <<<"$components"); i++)); do
    component=$(jq -r ".[$i]" <<<"$components")
    [ "$(yq 'has("patches")' "$root/kustomize/$path/$component/kustomization.yaml")" = true ] || continue
    if [ "$(build "$path" "$(jq -c "del(.[$i])" <<<"$components")" "$dir")" = "$full" ]; then
      echo "error: $path $components: the patches in $component change nothing"
    fi
  done
}

total=$(wc -l <"$work/lists.tsv" | tr -d ' ')
export -f build check
export root build_dir
# shellcheck disable=SC2016
seq "$total" | xargs -P8 -I{} bash -c 'set -euo pipefail; check {}' >"$work/errors"

errors=$(wc -l <"$work/errors" | tr -d ' ')
cat "$work/errors" >&2
echo "$count test cases, $total component lists, $errors failures"
[ "$errors" -eq 0 ]
