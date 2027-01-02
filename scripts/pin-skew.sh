#!/usr/bin/env bash
#
# pin-skew.sh - Fail if a Talos or Kubernetes pin is more than one minor past
# the same pin in the last vX.Y.0 tag. With --cloud, fail if the Kubernetes pin
# of a cloud facet differs from the default of its module.
#
# Usage:
#   scripts/pin-skew.sh --check
#   scripts/pin-skew.sh --cloud

set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

case "${1:-}" in
  --check | --cloud) ;;
  *) echo "usage: $0 --check|--cloud" >&2; exit 2 ;;
esac

FILES="contexts/_template/facets/config-talos.yaml
contexts/_template/facets/platform-aws.yaml
contexts/_template/facets/platform-azure.yaml
contexts/_template/facets/platform-docker.yaml
contexts/_template/facets/platform-gcp.yaml
terraform/cluster/aws-eks/variables.tf
terraform/cluster/azure-aks/variables.tf
terraform/cluster/gcp-gke/variables.tf"

# Prints "<kind> <index> <major>.<minor>" for each Talos or Kubernetes pin on stdin.
pins() {
  awk '
    /talos_version: "[0-9]+\.[0-9]+\.[0-9]+"/ || /talos_image_tag: "v[0-9]+\.[0-9]+\.[0-9]+"/ { kind = "talos" }
    /kubernetes_image_tag: "v[0-9]+\.[0-9]+\.[0-9]+"/ { kind = "kubernetes" }
    kind != "" && match($0, /[0-9]+\.[0-9]+\.[0-9]+/) {
      split(substr($0, RSTART, RLENGTH), v, ".")
      print kind, ++n[kind], v[1] "." v[2]
      kind = ""
      next
    }
    /^ *kubernetes_version: "[0-9]+\.[0-9]+"/ {
      match($0, /[0-9]+\.[0-9]+/)
      print "kubernetes", ++n["kubernetes"], substr($0, RSTART, RLENGTH)
      next
    }
    /^variable "kubernetes_version"/ { cloud = 1; next }
    cloud && /default *= *"[0-9]+\.[0-9]+"/ {
      match($0, /[0-9]+\.[0-9]+/)
      print "kubernetes", ++n["kubernetes"], substr($0, RSTART, RLENGTH)
      cloud = 0
    }
  '
}

if [ "$1" = "--cloud" ]; then
  rc=0
  while read -r platform module; do
    facet="contexts/_template/facets/platform-$platform.yaml"
    facet_pin="$(pins < "$facet" | awk '$1 == "kubernetes" { print $3 }')"
    module_pin="$(pins < "terraform/cluster/$module/variables.tf" | awk '$1 == "kubernetes" { print $3 }')"
    if [ -z "$facet_pin" ] || [ "$facet_pin" != "$module_pin" ]; then
      echo "::error file=$facet::kubernetes pin \"$facet_pin\" differs from \"$module_pin\" in terraform/cluster/$module/variables.tf"
      rc=1
    fi
  done <<< "aws aws-eks
azure azure-aks
gcp gcp-gke"
  [ "$rc" -ne 0 ] || echo "Each cloud facet has the Kubernetes version of its module."
  exit "$rc"
fi

minor_index() { echo "$1" | awk -F. '{ print $1 * 1000 + $2 }'; }

tag="$(git tag --list 'v[0-9]*.[0-9]*.0' --sort=-v:refname | head -1)"
if [ -z "$tag" ]; then
  echo "::error::no vX.Y.0 tag found; fetch tags with fetch-depth: 0"
  exit 1
fi

rc=0
for f in $FILES; do
  git cat-file -e "$tag:$f" 2>/dev/null || continue
  base="$(git show "$tag:$f" | pins)"
  while read -r kind idx cur; do
    old="$(echo "$base" | awk -v k="$kind" -v i="$idx" '$1 == k && $2 == i { print $3 }')"
    [ -n "$old" ] || old="$(echo "$base" | awk -v k="$kind" '$1 == k { print $3 }' | sort -V | head -1)"
    [ -n "$old" ] || continue
    if [ "$(minor_index "$cur")" -gt "$(( $(minor_index "$old") + 1 ))" ]; then
      echo "::error file=$f::$kind pin $cur is more than one minor past $old in $tag"
      rc=1
    fi
  done < <(pins < "$f")
done

if [ "$rc" -eq 0 ]; then
  echo "Talos and Kubernetes pins are within one minor of $tag."
fi
exit "$rc"
