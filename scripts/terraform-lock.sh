#!/usr/bin/env bash
#
# terraform-lock.sh - Fail if a module under terraform/ has no lock file or
# cannot initialize from it unchanged.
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

rc=0
while read -r dir; do
  if [ ! -f "$dir/.terraform.lock.hcl" ]; then
    echo "::error::$dir has no .terraform.lock.hcl"
    rc=1
  elif ! output="$(terraform -chdir="$dir" init -backend=false -lockfile=readonly -input=false -no-color 2>&1 </dev/null)"; then
    echo "::error::$dir does not initialize from its .terraform.lock.hcl"
    echo "$output"
    rc=1
  else
    echo "ok $dir"
  fi
done <<<"$modules"

exit "$rc"
