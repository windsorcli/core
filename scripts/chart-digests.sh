#!/usr/bin/env bash
# Fail when a Helm chart deploys an image by a digest that the chart sets itself.
#
# A digest in a chart cannot be rewritten in the blueprint, so a mirrored image with another digest
# fails to pull. Each digest in a chart is replaced with a marker, and the chart is rendered with the
# values of this repository. A marker in the output is a digest that no value overrides.
#
# The kustomize values are those of each HelmRelease base, alone, with each component below it, and
# with all of them where they build together. A Terraform value comes from a plan of the module with
# mocked providers.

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
  local dir=$1 digest n=0 file digests files
  : >"$dir.map"
  : >"$dir.sed"
  digests=$(grep -rhoE --exclude='*.md' "$DIGEST" "$dir" | sort -u)
  while IFS= read -r digest; do
    n=$((n + 1))
    printf '%064d\t%s\n' "$n" "$digest" >>"$dir.map"
    printf 's/%s/%064d/g\n' "$digest" "$n" >>"$dir.sed"
  done <<<"$digests"
  files=$(grep -rlE --exclude='*.md' "$DIGEST" "$dir")
  while IFS= read -r file; do
    sed -f "$dir.sed" "$file" >"$work/marked"
    cat "$work/marked" >"$file"
  done <<<"$files"
}

# substitute replaces each Flux variable with its default, or with "x" when the default is empty or
# absent. A quoted empty default stays empty.
substitute() {
  sed -E -e "s/\\\$\{[a-z0-9_]+:?[=-]''\}//g" \
    -e 's/\$\{[a-z0-9_]+:?[=-]([^}]+)\}/\1/g' \
    -e 's/\$\{[a-z0-9_]+(:?[=-])?\}/x/g'
}

# compose writes to $work/built what a kustomization of the components $@ builds.
compose() {
  local dir component status=0
  dir=$(mktemp -d "$work/tree/.build.XXXXXX")
  {
    printf 'apiVersion: kustomize.config.k8s.io/v1beta1\nkind: Kustomization\ncomponents:\n'
    for component in "$@"; do
      printf '  - ../%s\n' "$component"
    done
  } >"$dir/kustomization.yaml"
  kustomize build "$dir" >"$work/built" 2>"$work/built.log" || status=$?
  rm -rf "$dir"
  return "$status"
}

# build_release writes the release name, namespace and values of the HelmRelease $2 that the
# components $3... build, into $work/values/$1/.
build_release() {
  local out="$work/values/$1" name=$2 selected
  shift 2
  # The build output has the Flux variables of a name substituted too.
  selected=$(substitute <<<"$name")
  compose "$@" || {
    echo "error: kustomize build of $* failed:" >&2
    cat "$work/built.log" >&2
    return 1
  }
  mkdir "$out"
  substitute <"$work/built" |
    NAME="$selected" yq 'select(.kind == "HelmRelease" and .metadata.name == strenv(NAME))' >"$out/release"
  [ -s "$out/release" ] || {
    echo "error: the build of $* has no HelmRelease $selected" >&2
    return 1
  }
  yq '.spec.releaseName // .metadata.name' "$out/release" >"$out/name"
  yq '.spec.targetNamespace // .metadata.namespace' "$out/release" >"$out/namespace"
  yq '.spec.values // {}' "$out/release" >"$out/00.yaml"
}

# releases lists each HelmRelease base as file<TAB>name<TAB>chart. A chartRef names its
# OCIRepository, whose name can differ from the chart that ends its url.
releases() {
  local files file
  find kustomize -name oci-repository.yaml -not -path '*/chart-registry/*' -exec \
    yq -N 'select(.kind == "OCIRepository") | .metadata.name + " " + (.spec.url | sub(".*/", ""))' {} + >"$work/refs"
  files=$(grep -rl --include='helm-release.yaml' --exclude-dir=patches 'kind: HelmRelease' kustomize | sort)
  while IFS= read -r file; do
    yq -N 'select(.kind == "HelmRelease" and (.spec.chart or .spec.chartRef)) |
      [filename, .metadata.name, .spec.chart.spec.chart // ("ref:" + .spec.chartRef.name)] | @tsv' "$file"
  done <<<"$files" | awk -F'\t' -v OFS='\t' -v refs="$work/refs" '
    BEGIN { while ((getline line < refs) > 0) { split(line, f, " "); chart["ref:" f[1]] = f[2] } }
    $3 ~ /^ref:/ { if (!($3 in chart)) { print "error: " $1 ": no OCIRepository " substr($3, 5) > "/dev/stderr"; exit 1 }; $3 = chart[$3] }
    { print }'
}

# kustomize_values writes the values of each kustomize install of the chart $1.
kustomize_values() {
  local chart=$1 file base name release_chart found dir component sibling list i=0
  while IFS=$'\t' read -r file name release_chart; do
    [ "$release_chart" = "$chart" ] || continue
    base="${file#kustomize/}"
    base="${base%/*}"
    local components=()
    list=$(find "kustomize/$base" -mindepth 2 -name kustomization.yaml -not -path '*/chart-registry/*' | sort)
    while IFS= read -r component; do
      [ -n "$component" ] || continue
      grep -q '^kind: Component' "$component" || continue
      dir="${component#kustomize/}"
      components+=("${dir%/*}")
    done <<<"$list"
    # A patch outside the base directory would go unrendered.
    found=$(NAME="$name" find kustomize -name '*.yaml' -not -path '*/chart-registry/*' -exec \
      yq -N 'select(tag == "!!map") | select(.kind == "HelmRelease" and .metadata.name == strenv(NAME)) |
        filename' {} +)
    while IFS= read -r dir; do
      case "$dir" in
        "" | "kustomize/$base/"*) ;;
        *) echo "error: $dir has a HelmRelease $name outside kustomize/$base" >&2 && return 1 ;;
      esac
    done <<<"$found"

    build_release "$chart.$((i += 1))" "$name" "$base"
    for component in ${components[@]+"${components[@]}"}; do
      # A nested component builds only after the components that contain it.
      local chain=()
      for dir in "${components[@]}"; do
        [[ "$component" != "$dir/"* ]] || chain+=("$dir")
      done
      # A component can patch a list that a sibling creates, so it then builds on top of that one.
      if ! compose "$base" ${chain[@]+"${chain[@]}"} "$component"; then
        for sibling in "${components[@]}"; do
          if compose "$base" "$sibling" ${chain[@]+"${chain[@]}"} "$component"; then
            chain=("$sibling" ${chain[@]+"${chain[@]}"})
            break
          fi
        done
      fi
      build_release "$chart.$((i += 1))" "$name" "$base" ${chain[@]+"${chain[@]}"} "$component"
    done
    # Components that are alternatives to each other have no combined build.
    if compose "$base" ${components[@]+"${components[@]}"}; then
      build_release "$chart.$((i += 1))" "$name" "$base" ${components[@]+"${components[@]}"}
    fi
  done <<<"$RELEASES"
}

# terraform_values writes the values that the module $1 gives the chart $2, from a helm_release or
# the values.yaml key of a ConfigMap. The x values satisfy the required variables of cni/cilium.
terraform_values() {
  local module=$1 chart=$2 dir="$work/tf-$2" out="$work/values/$2.terraform" entries count i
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
    terraform -chdir="$dir" test -verbose -json; } >"$work/tf.log" 2>&1; then
    echo "error: terraform plan of $module failed:" >&2
    cat "$work/tf.log" >&2
    return 1
  fi
  entries=$(grep '^{' "$work/tf.log" | jq -c --arg chart "$chart" 'select(.type == "test_plan") |
    [.. | objects | select(.type? == "helm_release") | .change.after | select(.chart == $chart) | .values[]] +
    [.. | objects | select(.type? == "kubernetes_config_map_v1") | .change.after.data["values.yaml"]? // empty]')
  count=$(jq 'length' <<<"$entries")
  [ "${count:-0}" -gt 0 ] || {
    echo "error: terraform/$module: found no values for the chart $chart" >&2
    return 1
  }
  mkdir "$out"
  for ((i = 0; i < count; i++)); do
    jq -r ".[$i]" <<<"$entries" >"$out/$(printf '%02d' "$i").yaml"
  done
  echo "$chart" >"$out/name"
  echo kube-system >"$out/namespace"
}

# render records in $work/found each marker that the chart in $1 renders with the values in $2/.
render() {
  local dir=$1 values=$2 label=$3 out="$work/rendered" file args=()
  for file in "$values"/*.yaml; do
    args+=(--values "$file")
  done
  if ! helm template "$(cat "$values/name")" "$dir"/* --namespace "$(cat "$values/namespace")" \
    --api-versions monitoring.coreos.com/v1 \
    "${args[@]}" >"$out" 2>"$out.log"; then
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
RELEASES=$(releases)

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

  rm -rf "$work/values/"*
  kustomize_values "$chart"
  for entry in "${TF_CHARTS[@]}"; do
    if [ "${entry#* }" = "$chart" ]; then
      terraform_values "${entry% *}" "$chart"
    fi
  done

  count=0
  for values in "$work/values/"*; do
    [ -d "$values" ] || break
    render "$dir" "$values" "$chart $version"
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
    markers=$(grep -oE "$MARKER" <<<"$line")
    while IFS= read -r marker; do
      real=$(awk -v m="$marker" '$1 == m {print $2}' "$work/charts/$chart-$version.map")
      line=${line//$marker/$real}
    done <<<"$markers"
    echo "error: $line" >&2
  done
  echo "Set each image above, with its digest, in the values that this repository gives the chart." >&2
  exit 1
fi
