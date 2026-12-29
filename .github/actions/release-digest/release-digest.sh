#!/usr/bin/env bash
# Writes the blueprint digest and its verify command into the notes of the release TAG.
# Replaces the block that an earlier run wrote.
set -euo pipefail

BEGIN='<!-- BEGIN blueprint-digest -->'
END='<!-- END blueprint-digest -->'

if ! [[ "$DIGEST" =~ ^sha256:[0-9a-f]{64}$ ]]; then
  echo "::error::The digest MUST be sha256:<64 hex characters>, got '${DIGEST}'"
  exit 1
fi

if ! notes=$(gh release view "$TAG" --json body --jq .body); then
  echo "::error::Cannot read the release ${TAG}. Create the release, then rerun this job."
  exit 1
fi

file=$(mktemp)
{
  awk -v b="$BEGIN" -v e="$END" '
    index($0, b) { skip = 1 }
    !skip { lines[++n] = $0; if ($0 !~ /^[[:space:]]*$/) last = n }
    index($0, e) { skip = 0 }
    END { for (i = 1; i <= last; i++) print lines[i] }
  ' <<<"$notes"
  cat <<BLOCK

${BEGIN}
## Blueprint

\`${IMAGE}:${TAG}@${DIGEST}\`

\`\`\`bash
cosign verify \\
  --certificate-identity ${IDENTITY} \\
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \\
  ${IMAGE}@${DIGEST}
\`\`\`
${END}
BLOCK
} >"$file"

gh release edit "$TAG" --notes-file "$file"
