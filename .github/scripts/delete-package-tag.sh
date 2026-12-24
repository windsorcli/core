#!/bin/sh
# Deletes each version of a ghcr.io container package whose sole tag is <tag>.
# Usage: delete-package-tag.sh <owner> <package> <tag>
set -eu

versions="/orgs/$1/packages/container/$2/versions"
ids=$(gh api --paginate "$versions" --jq ".[] | select(.metadata.container.tags == [\"$3\"]) | .id")
for id in $ids; do
  gh api -X DELETE "${versions}/${id}"
  echo "Deleted version ${id} of ghcr.io/$1/$2:$3"
done
