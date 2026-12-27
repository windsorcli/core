#!/usr/bin/env bash
# vendor-commit.sh <dir> commits the vendor patch in <dir> onto HEAD_SHA of BRANCH and prints the commit.
set -euo pipefail

dir="$1"
max_bytes=$((50 * 1024 * 1024))

fail() {
  echo "$1" >&2
  exit 1
}

[[ "$BRANCH" =~ ^renovate/[A-Za-z0-9._/-]+$ ]] || fail "not a Renovate branch: $BRANCH"
[[ "$HEAD_SHA" =~ ^[0-9a-f]{40}$ ]] || fail "not a commit SHA: $HEAD_SHA"
[[ "$(cat "$dir/head-sha")" == "$HEAD_SHA" ]] || fail "the patch was written for another commit"

size=$(wc -c < "$dir/vendor.patch")
((size > 0)) || exit 0
((size <= max_bytes)) || fail "the patch has $size bytes, over the limit of $max_bytes"

git fetch --quiet --no-tags --depth=1 origin "$HEAD_SHA"

# Applies the patch to a temporary index with no work tree.
index_dir=$(mktemp -d)
trap 'rm -rf "$index_dir"' EXIT
export GIT_INDEX_FILE="$index_dir/index"
git read-tree "$HEAD_SHA"
git apply --cached --whitespace=nowarn "$dir/vendor.patch"
tree=$(git write-tree)
[[ "$tree" != "$(git rev-parse "$HEAD_SHA^{tree}")" ]] || exit 0

while IFS= read -r -d '' meta && IFS= read -r -d '' path; do
  mode=$(cut -d' ' -f2 <<<"$meta")
  case "$path" in
    kustomize/* | contexts/_template/manifests/* | terraform/*/README.md) ;;
    *) fail "the patch changes a path outside the vendored folders: $path" ;;
  esac
  case "$mode" in
    000000 | 100644 | 100755) ;;
    *) fail "the patch sets mode $mode on $path" ;;
  esac
  echo "vendored: $path" >&2
done < <(git diff-tree -r -z --no-renames "$HEAD_SHA" "$tree")

# The author email is listed in gitIgnoredAuthors in .github/renovate.json.
GIT_AUTHOR_NAME=windsor-vendor GIT_AUTHOR_EMAIL=vendor@windsorcli.invalid \
  GIT_COMMITTER_NAME=windsor-vendor GIT_COMMITTER_EMAIL=vendor@windsorcli.invalid \
  git commit-tree "$tree" -p "$HEAD_SHA" -m "chore(vendor): Regenerate vendored files"
