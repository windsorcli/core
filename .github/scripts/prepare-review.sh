#!/usr/bin/env bash
# Writes the PR under review to pr-review/ in the workspace, as data for the
# model: diff.patch (diffstat and patch against the merge base) and head/ (the
# files at the PR head). Nothing in pr-review/ is run. A symlink in the PR
# becomes a plain file that holds the link target. The diff and the files use
# the Git attributes of the base branch.
#
# Outputs head_sha. When EVENT_HEAD_SHA is set and is not the live PR head,
# writes nothing and leaves head_sha empty. With COMMENTED_AT set, accepts only
# a head commit that CI saw before that time.
#
# Required env: GH_TOKEN, GH_REPO (owner/repo), PR_NUMBER.
# Optional env: EVENT_HEAD_SHA, COMMENTED_AT (ISO 8601).
set -euo pipefail

: "${GH_REPO:?}" "${PR_NUMBER:?}"

OUT=pr-review

PR_JSON="$(gh api "repos/$GH_REPO/pulls/$PR_NUMBER")"
HEAD_SHA="$(jq -r .head.sha <<< "$PR_JSON")"
BASE_REF="$(jq -r .base.ref <<< "$PR_JSON")"

if [ -n "${EVENT_HEAD_SHA:-}" ] && [ "$HEAD_SHA" != "$EVENT_HEAD_SHA" ]; then
  echo "::notice::Event head $EVENT_HEAD_SHA is stale (live head $HEAD_SHA). The newer event reviews it."
  exit 0
fi

if [ -n "${COMMENTED_AT:-}" ]; then
  PUSHED_AT="$(gh api "repos/$GH_REPO/actions/runs?head_sha=$HEAD_SHA&event=pull_request" \
    --jq '[.workflow_runs[].created_at] | min // empty')"
  if [ -z "$PUSHED_AT" ] || [[ "$PUSHED_AT" > "$COMMENTED_AT" ]]; then
    echo "::error::Head $HEAD_SHA has no push recorded before the /review comment. Comment /review again to review it."
    exit 1
  fi
fi

git fetch --quiet --no-tags origin "refs/heads/$BASE_REF"
BASE_SHA="$(git rev-parse FETCH_HEAD)"
git fetch --quiet --no-tags origin "$HEAD_SHA"

mkdir -p "$OUT/head"
git --attr-source="$BASE_SHA" diff --no-color --no-ext-diff --no-textconv --stat --patch \
  "$BASE_SHA...$HEAD_SHA" > "$OUT/diff.patch"

INDEX="$(mktemp -d)/index"
GIT_INDEX_FILE="$INDEX" git read-tree "$HEAD_SHA"
GIT_INDEX_FILE="$INDEX" GIT_LFS_SKIP_SMUDGE=1 \
  git --attr-source="$BASE_SHA" -c core.symlinks=false checkout-index --all --prefix="$OUT/head/"

echo "head_sha=$HEAD_SHA" >> "$GITHUB_OUTPUT"
