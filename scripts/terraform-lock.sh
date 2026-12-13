#!/usr/bin/env bash
#
# terraform-lock.sh - Fail if a module under terraform/ has no lock file,
# cannot initialize from it unchanged, or has a provider with fewer than four
# h1: hashes (linux_amd64, linux_arm64, darwin_amd64, darwin_arm64).
#
# Usage:
#   scripts/terraform-lock.sh --check

set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

modules="$(find terraform -name '*.tf' -not -path '*/.terraform/*' -exec dirname {} \; | sort -u)"
if [ -z "$modules" ]; then
  echo "::error::no Terraform modules found under terraform/"
  exit 1
fi

min_h1=4

rc=0
while read -r dir; do
  if [ ! -f "$dir/.terraform.lock.hcl" ]; then
    echo "::error::$dir has no .terraform.lock.hcl"
    rc=1
  elif ! output="$(terraform -chdir="$dir" init -backend=false -lockfile=readonly -input=false -no-color 2>&1 </dev/null)"; then
    echo "::error::$dir does not initialize from its .terraform.lock.hcl"
    echo "$output"
    rc=1
  elif short="$(awk -v min="$min_h1" '
    /^provider /  { name = $2; n = 0 }
    /"h1:/        { n++ }
    /^}/          { if (name != "" && n < min) print name " has " n " h1: hashes"; name = "" }
  ' "$dir/.terraform.lock.hcl")" && [ -n "$short" ]; then
    echo "::error::$dir lock file needs $min_h1 h1: hashes per provider; run terraform providers lock with the four -platform flags"
    echo "$short"
    rc=1
  else
    echo "ok $dir"
  fi
done <<<"$modules"

exit "$rc"
