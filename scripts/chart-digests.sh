#!/usr/bin/env bash
# Fail when a Helm chart deploys an image by a digest that the chart sets itself.
#
# A digest in a chart cannot be rewritten in the blueprint, so a mirrored image with another digest
# fails to pull. Each digest in a chart is replaced with a marker, and the chart is rendered with the
# values of this repository. A marker in the output is a digest that no value overrides.
#
# The kustomize values are those of each HelmRelease base, alone, with each component below it, and
# with all of them. A Terraform value comes from a plan of the module with mocked providers.

set -euo pipefail

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/charts" "$work/values"

# Terraform modules that install a chart, as "<module> <chart>".
TF_CHARTS=(
  "cni/cilium cilium"
  "gitops/flux flux-operator"
  "gitops/flux flux-instance"
)

# A digest is any 64 hex characters, since a template can add the sha256: prefix.
DIGEST='[a-f0-9]{64}'
MARKER='0{56}[0-9]{8}'

# pull downloads one chart and unpacks it and its subcharts into $work/charts/<chart>-<version>.
pull() {
  local chart=$1 version=$2 upstream=$3 dir="$work/charts/$1-$2" attempt sub
  local args=("$upstream")
  [[ "$upstream" == oci://* ]] || args=("${upstream#* }" --repo "${upstream%% *}")
  for attempt in 1 2 3; do
    rm -rf "$dir"
    if helm pull "${args[@]}" --version "$version" --untar --untardir "$dir" >"$dir.log" 2>&1; then
      while sub=$(find "$dir" -name '*.tgz' | head -n1) && [ -n "$sub" ]; do
        tar -xzf "$sub" -C "$(dirname "$sub")"
        rm "$sub"
      done
      return 0
    fi
    sleep $((attempt * 3))
  done
  echo "error: helm pull of $chart $version failed:" >&2
  cat "$dir.log" >&2
  return 1
}

# has_digest reports whether a file that Helm renders has a digest outside a comment line.
has_digest() {
  grep -rhE --exclude='*.md' --exclude='*.schema.json' --exclude=Chart.lock --exclude-dir=ci "$DIGEST" "$1" |
    grep -vE '^[[:space:]]*#' | grep -E "$DIGEST" >/dev/null
}

# mark replaces each digest in a chart with a numbered marker, and records the pairs in $1.map.
mark() {
  local dir=$1 digest n=0 file
  : >"$dir.map"
  : >"$dir.sed"
  while IFS= read -r digest; do
    n=$((n + 1))
    printf '%064d\t%s\n' "$n" "$digest" >>"$dir.map"
    printf 's/%s/%064d/g\n' "$digest" "$n" >>"$dir.sed"
  done < <(grep -rhoE --exclude='*.md' "$DIGEST" "$dir" | sort -u)
  while IFS= read -r file; do
    sed -f "$dir.sed" "$file" >"$work/marked"
    cat "$work/marked" >"$file"
  done < <(grep -rlE --exclude='*.md' "$DIGEST" "$dir")
}

# substitute replaces each Flux variable with its default, or with "x" when it has none.
substitute() {
  sed -E -e "s/\\\$\{[a-z0-9_]+:?[=-]''\}//g" \
    -e 's/\$\{[a-z0-9_]+:?[=-]([^}]*)\}/\1/g' \
    -e 's/\$\{[a-z0-9_]+\}/x/g'
}

# build_release writes the release name, namespace and values of the HelmRelease $2 that a
# kustomization of the components $3... builds, as $work/values/$1.*
build_release() {
  local out="$work/values/$1" name=$2 dir component
  shift 2
  dir=$(mktemp -d "$work/tree/.build.XXXXXX")
  {
    printf 'apiVersion: kustomize.config.k8s.io/v1beta1\nkind: Kustomization\ncomponents:\n'
    for component in "$@"; do
      printf '  - ../%s\n' "$component"
    done
  } >"$dir/kustomization.yaml"
  kustomize build "$dir" | substitute |
    yq "select(.kind == \"HelmRelease\" and .metadata.name == \"$name\")" >"$out.release"
  rm -rf "$dir"
  yq '.spec.releaseName // .metadata.name' "$out.release" >"$out.name"
  yq '.spec.targetNamespace // .metadata.namespace' "$out.release" >"$out.namespace"
  yq '.spec.values // {}' "$out.release" >"$out.yaml"
}

# kustomize_values writes the values of each kustomize install of the chart $1.
kustomize_values() {
  local chart=$1 file base name dir component i=0
  while IFS= read -r file; do
    base="${file#kustomize/}"
    base="${base%/*}"
    while IFS= read -r name; do
      [ -n "$name" ] || continue
      local components=()
      while IFS= read -r component; do
        grep -q '^kind: Component' "$component" || continue
        dir="${component#kustomize/}"
        components+=("${dir%/*}")
      done < <(find "kustomize/$base" -mindepth 2 -name kustomization.yaml -not -path '*/chart-registry/*' | sort)
      # A patch outside the base directory would go unrendered.
      while IFS= read -r dir; do
        case "$dir" in
          "kustomize/$base/"*) ;;
          *) echo "error: $dir has a HelmRelease $name outside kustomize/$base" >&2 && return 1 ;;
        esac
      done < <(find kustomize -name '*.yaml' -not -path '*/chart-registry/*' -exec \
        yq -N "select(.kind == \"HelmRelease\" and .metadata.name == \"$name\") | filename" {} + 2>/dev/null | sort -u)

      build_release "$chart.$((i += 1))" "$name" "$base"
      for component in ${components[@]+"${components[@]}"}; do
        build_release "$chart.$((i += 1))" "$name" "$base" "$component"
      done
      build_release "$chart.$((i += 1))" "$name" "$base" ${components[@]+"${components[@]}"}
    done < <(CHART="$chart" yq -N 'select(.kind == "HelmRelease") |
      select(.spec.chart.spec.chart == strenv(CHART) or .spec.chartRef.name == strenv(CHART)) | .metadata.name' "$file")
  done < <(grep -rl --include='helm-release.yaml' --exclude-dir=patches 'kind: HelmRelease' kustomize | sort)
}

# terraform_values writes the values that the module $1 gives the chart $2, from a helm_release or
# the values.yaml key of a ConfigMap. The x values satisfy the required variables of cni/cilium.
terraform_values() {
  local module=$1 chart=$2 dir="$work/tf-$2" out="$work/values/$2.terraform"
  cp -R "terraform/$module" "$dir"
  rm -rf "$dir"/*.tftest.hcl "$dir/.terraform"
  {
    sed -n '/required_providers/,/^  }/s/^ *\([a-z0-9]*\) *= *{.*/mock_provider "\1" {}/p' "$dir/main.tf"
    printf 'run "render" {\n  command = plan\n'
    if [ "$module" = cni/cilium ]; then
      printf '  variables {\n    k8s_service_host = "x"\n'
      printf '    image_tags = { cilium = "x", operator = "x", envoy = "x", certgen = "x" }\n  }\n'
    fi
    printf '}\n'
  } >"$dir/render.tftest.hcl"
  if ! { terraform -chdir="$dir" init -input=false -backend=false &&
    terraform -chdir="$dir" test -verbose -json; } >"$out.log" 2>&1; then
    echo "error: terraform plan of $module failed:" >&2
    cat "$out.log" >&2
    return 1
  fi
  grep '^{' "$out.log" | jq -r --arg chart "$chart" 'select(.type == "test_plan") |
    [.. | objects | select(.type? == "helm_release") | .change.after | select(.chart == $chart) | .values[]] +
    [.. | objects | select(.type? == "kubernetes_config_map_v1") | .change.after.data["values.yaml"]? // empty] |
    .[0] // empty' >"$out.yaml"
  [ -s "$out.yaml" ] || {
    echo "error: terraform/$module: found no values for the chart $chart" >&2
    return 1
  }
  echo "$chart" >"$out.name"
  echo kube-system >"$out.namespace"
}

# render records in $work/found each marker that the chart in $1 renders with the values $2.
render() {
  local dir=$1 values=$2 label=$3 out="$work/rendered"
  if ! helm template "$(cat "$values.name")" "$dir"/* --namespace "$(cat "$values.namespace")" \
    --api-versions monitoring.coreos.com/v1 \
    --values "$values.yaml" >"$out" 2>"$out.log"; then
    echo "error: helm template of $label failed:" >&2
    cat "$out.log" >&2
    return 1
  fi
  yq -o=json -I=0 "$out" | jq -r --arg label "$label" --arg marker "$MARKER" '
    select(. != null) |
    "\(.kind)/\(.metadata.name)" as $object |
    .. | strings | split("\n")[] | select(test($marker)) |
    "\($label): \($object): \(gsub("^\\s+|\\s+$"; ""))"' >>"$work/found"
}

rows=$(scripts/charts.sh --list)

# Pull in parallel, since most of the time is network.
pids=()
while IFS=$'\t' read -r chart version upstream; do
  pull "$chart" "$version" "$upstream" &
  pids+=($!)
  if [ "${#pids[@]}" -ge 10 ]; then
    wait "${pids[0]}"
    pids=("${pids[@]:1}")
  fi
done <<<"$rows"
for pid in "${pids[@]}"; do
  wait "$pid"
done

cp -R kustomize "$work/tree"
: >"$work/found"
while IFS=$'\t' read -r chart version _; do
  dir="$work/charts/$chart-$version"
  has_digest "$dir" || continue
  mark "$dir"

  rm -f "$work/values/"*
  kustomize_values "$chart"
  for entry in "${TF_CHARTS[@]}"; do
    [ "${entry#* }" != "$chart" ] || terraform_values "${entry% *}" "$chart"
  done

  count=0
  for values in "$work/values/"*.yaml; do
    [ -f "$values" ] || break
    render "$dir" "${values%.yaml}" "$chart $version"
    count=$((count + 1))
  done
  [ "$count" -gt 0 ] || {
    echo "error: chart $chart $version has image digests, but nothing here gives its values" >&2
    exit 1
  }
  echo "$chart $version: checked $count sets of values"
  cat "$dir.map" >>"$work/map"
done <<<"$rows"

if [ -s "$work/found" ]; then
  # Restore the real digest in each message.
  sort -u "$work/found" | while IFS= read -r line; do
    chart="${line%% *}"
    version="${line#* }"
    version="${version%%:*}"
    marker=$(grep -oE "$MARKER" <<<"$line" | head -n1)
    real=$(awk -v m="$marker" '$1 == m {print $2}' "$work/charts/$chart-$version.map")
    echo "error: ${line/$marker/$real}" >&2
  done
  echo "Set each image above, with its digest, in the values that this repository gives the chart." >&2
  exit 1
fi
