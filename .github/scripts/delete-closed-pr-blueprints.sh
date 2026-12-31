#!/bin/sh
# Deletes each version of a ghcr.io container package whose sole tag is pr-<number> of a closed pull request.
# Usage: delete-closed-pr-blueprints.sh <owner> <package>
set -eu

versions="/orgs/$1/packages/container/$2/versions"
# The version list MUST be read before the open pull request list.
tagged=$(gh api --paginate "$versions" --jq '.[] | select(.metadata.container.tags | length == 1 and (.[0] | test("^pr-[0-9]+$"))) | "\(.id) \(.metadata.container.tags[0])"')
open=$(gh api --paginate "repos/${GITHUB_REPOSITORY}/pulls?state=open" --jq '.[] | "pr-\(.number)"')

echo "$tagged" | while read -r id tag; do
  [ -n "$id" ] || continue
  if echo "$open" | grep -qx "$tag"; then
    continue
  fi
  gh api -X DELETE "${versions}/${id}"
  echo "Deleted version ${id} of ghcr.io/$1/$2:${tag}"
done
