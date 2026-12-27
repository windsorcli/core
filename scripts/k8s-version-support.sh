#!/usr/bin/env bash
#
# k8s-version-support.sh - Fail if an EKS, AKS or GKE default version is more than
# one minor behind the newest release, or within 90 days of the end of standard
# support. Exits 1 for a stale pin and 2 if a pin or its data cannot be read.
#
# Usage:
#   scripts/k8s-version-support.sh --check

set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

[ "${1:-}" = "--check" ] || { echo "usage: $0 --check" >&2; exit 2; }

API="${ENDOFLIFE_API:-https://endoflife.date/api/v1/products}"

CLUSTERS="aws-eks amazon-eks
azure-aks azure-kubernetes-service
gcp-gke google-kubernetes-engine"

rc=0
while read -r module product; do
  file="terraform/cluster/$module/variables.tf"
  pin="$(awk '
    /^variable "kubernetes_version"/ { block = 1 }
    block && /default *= *"[0-9]+\.[0-9]+"/ { match($0, /[0-9]+\.[0-9]+/); print substr($0, RSTART, RLENGTH); exit }
  ' "$file")"
  [ -n "$pin" ] || { echo "$file: no default kubernetes_version" >&2; exit 2; }

  data="$(curl -sSf --retry 3 "$API/$product")" || { echo "$product: request failed" >&2; exit 2; }

  # Prints "<newest> <end of standard support> <days left>" for the pinned version.
  line="$(jq -er --arg pin "$pin" '
    def minor: split(".") | map(tonumber);
    (.result.releases | map(.name) | max_by(minor)) as $newest
    | .result.releases[] | select(.name == $pin)
    | "\($newest) \(.eolFrom) \(((.eolFrom + "T00:00:00Z" | fromdate) - now) / 86400 | floor)"
  ' <<<"$data")" || { echo "$product: no support date for $pin" >&2; exit 2; }
  read -r newest end days <<<"$line"

  behind=$(( (${newest%.*} - ${pin%.*}) * 1000 + ${newest#*.} - ${pin#*.} ))
  if [ "$behind" -gt 1 ]; then
    echo "- \`$file\` defaults to $pin, $behind minors behind $newest."
    rc=1
  fi
  if [ "$days" -lt 90 ]; then
    echo "- \`$file\` defaults to $pin, which leaves standard support on $end."
    rc=1
  fi
done <<<"$CLUSTERS"

[ "$rc" -ne 0 ] || echo "EKS, AKS and GKE defaults are current."
exit "$rc"
