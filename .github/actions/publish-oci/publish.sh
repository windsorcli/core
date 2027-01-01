#!/usr/bin/env bash
# Runs one step of the publish-oci action: preflight, push, sbom, sign, verify, or tag.
# Reads its inputs from the environment that action.yml sets for the step.
set -euo pipefail

SIGNATURE_TYPE=https://sigstore.dev/cosign/sign/v1
METADATA=contexts/_template/metadata.yaml

fail() {
  echo "::error::$*" >&2
  exit 1
}

# Fails when a v* tag is in the registry, or when the registry cannot say that it is absent.
refuse_existing_release() {
  local out
  case "$TAG" in v*) ;; *) return 0 ;; esac
  if out=$(crane digest "${IMAGE}:${TAG}" 2>&1); then
    fail "${IMAGE}:${TAG} exists. A release tag MUST NOT move. Publish a new version."
  fi
  if ! grep -Eq 'MANIFEST_UNKNOWN|NAME_UNKNOWN' <<<"$out"; then
    fail "Cannot check whether ${IMAGE}:${TAG} exists: $(tail -n 1 <<<"$out")"
  fi
}

# Prints the newest X.Y.Z released below the minor of a v* TAG, or nothing.
upgrade_floor() {
  local out minor
  case "$TAG" in v*) ;; *) return 0 ;; esac
  [[ "$TAG" =~ ^v([0-9]+)\.([0-9]+)\. ]] || fail "The release tag '${TAG}' MUST have the form vX.Y.Z"
  minor="v${BASH_REMATCH[1]}.${BASH_REMATCH[2]}.0"
  if ! out=$(crane ls "$IMAGE" 2>&1); then
    grep -q NAME_UNKNOWN <<<"$out" || fail "Cannot list the tags of ${IMAGE}: $(tail -n 1 <<<"$out")"
    return 0
  fi
  { grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' <<<"$out" || true; echo "$minor"; } |
    sort -V -u | awk -v m="$minor" '$0 == m { if (prev) print substr(prev, 2); exit } { prev = $0 }'
}

preflight() {
  case "$SIGN" in true | false) ;; *) fail "The 'sign' input MUST be 'true' or 'false', got '${SIGN}'" ;; esac
  if [ "$SIGN" = true ] && [ -z "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ]; then
    fail "Cannot sign ${IMAGE}. Add 'id-token: write' and 'attestations: write' to the permissions of the calling job. Set the 'sign' input to 'false' only for a blueprint that is not a release."
  fi
  refuse_existing_release
}

# Builds the blueprint into a registry on the runner and copies it to IMAGE by digest, without a tag.
push() {
  local log port staged pushed floor saved annotation
  log=$(mktemp)
  crane registry serve --address localhost:0 >"$log" 2>&1 &
  # shellcheck disable=SC2064
  trap "kill $! 2>/dev/null || true" EXIT
  for _ in $(seq 50); do
    port=$(sed -n 's/.*serving on port \([0-9]*\).*/\1/p' "$log")
    [ -n "$port" ] && break
    sleep 0.2
  done
  [ -n "$port" ] || fail "The local registry did not start: $(cat "$log")"

  floor=$(upgrade_floor)
  if [ -n "$floor" ]; then
    [ -f "$METADATA" ] || fail "${METADATA} is missing, so the publish cannot set upgrade.from. Add the file."
    ! grep -q '^upgrade:' "$METADATA" || fail "${METADATA} has an 'upgrade:' key, which the publish sets. Remove it."
    saved=$(mktemp)
    cp "$METADATA" "$saved"
    printf '\nupgrade:\n  from: ">=%s"\n' "$floor" >>"$METADATA"
  fi

  staged="localhost:${port}/${IMAGE#*/}"
  windsor push "oci://${staged}:${TAG}"
  [ -z "$floor" ] || cp "$saved" "$METADATA"
  pushed=$(crane digest "${staged}:${TAG}")
  crane copy "${staged}@${pushed}" "${IMAGE}@${pushed}"
  if [ -n "$floor" ]; then
    annotation=$(crane manifest "${IMAGE}@${pushed}" | jq -r '.annotations["windsorcli.dev/upgrade-from"]')
    [ "$annotation" = ">=${floor}" ] ||
      fail "${IMAGE}@${pushed} has upgrade-from '${annotation}', expected '>=${floor}'. Install a windsor CLI that supports upgrade.from."
  fi
  echo "digest=${pushed}" >>"$GITHUB_OUTPUT"
}

# Writes the SPDX SBOM: the packages that syft finds, plus the charts and images in artifact-manifest.cdx.json.
sbom() {
  local dir scan
  dir=$(mktemp -d)
  scan=$(mktemp)
  crane blob "${IMAGE}@$(crane manifest "${IMAGE}@${DIGEST}" | jq -r '.layers[0].digest')" | tar -xz -C "$dir"
  "$SYFT" scan "dir:${dir}" --source-name "$IMAGE" --source-version "$DIGEST" -o "spdx-json=${scan}"
  if [ ! -f "${dir}/artifact-manifest.cdx.json" ]; then
    mv "$scan" "$SBOM"
    return
  fi
  jq --slurpfile bom "${dir}/artifact-manifest.cdx.json" '
    first(.relationships[] | select(.relationshipType == "DESCRIBES") | .relatedSpdxElement) as $root
    | [$bom[0].components // [] | to_entries[] | {
        name: .value.name,
        SPDXID: "SPDXRef-Artifact-\(.key)",
        versionInfo: (.value.version // "NOASSERTION"),
        supplier: "NOASSERTION",
        downloadLocation: "NOASSERTION",
        filesAnalyzed: false,
        licenseConcluded: "NOASSERTION",
        licenseDeclared: "NOASSERTION",
        copyrightText: "NOASSERTION",
        primaryPackagePurpose: (if .value.type == "container" then "CONTAINER" else "APPLICATION" end),
        checksums: [.value.hashes[]? | select(.alg == "SHA-256") | {algorithm: "SHA256", checksumValue: .content}],
        externalRefs: [.value.purl // empty | {referenceCategory: "PACKAGE-MANAGER", referenceType: "purl", referenceLocator: .}]
      }] as $artifacts
    | .packages += $artifacts
    | .relationships += [$artifacts[] | {spdxElementId: $root, relatedSpdxElement: .SPDXID, relationshipType: "DEPENDS_ON"}]
  ' "$scan" >"$SBOM"
}

set_verify_args() {
  VERIFY_ARGS=(--certificate-identity "$IDENTITY" --certificate-oidc-issuer "$ISSUER")
}

# The predicate type MUST be checked, because cosign before v3.1.6 accepts an attestation as a signature.
verify_signature() {
  cosign verify "${VERIFY_ARGS[@]}" "${IMAGE}@${DIGEST}" |
    jq -e --arg type "$SIGNATURE_TYPE" --arg digest "$DIGEST" \
      'any(.[].critical; .type == $type and .image["docker-manifest-digest"] == $digest)' >/dev/null
}

verify_attestation() {
  cosign verify-attestation "${VERIFY_ARGS[@]}" --type "$1" "${IMAGE}@${DIGEST}" >/dev/null
}

# Tries a check three times, because the registry can serve a stale referrers index.
retry() {
  local attempt
  for attempt in 1 2 3; do
    "$@" && return 0
    [ "$attempt" = 3 ] || sleep "${RETRY_DELAY:-10}"
  done
  return 1
}

# Signs the digest and attests the SBOM. Each write waits until the registry serves the entry before it,
# because a write from a stale referrers index drops that entry.
sign() {
  set_verify_args
  retry verify_attestation slsaprovenance1 || fail "${IMAGE}@${DIGEST} has no SLSA provenance from ${IDENTITY}"
  cosign sign --yes "${IMAGE}@${DIGEST}"
  retry verify_signature || fail "${IMAGE}@${DIGEST} has no image signature from ${IDENTITY}"
  cosign attest --yes --type spdxjson --predicate "$SBOM" "${IMAGE}@${DIGEST}"
}

verify() {
  set_verify_args
  retry verify_signature || fail "${IMAGE}@${DIGEST} has no image signature from ${IDENTITY}"
  retry verify_attestation spdxjson || fail "${IMAGE}@${DIGEST} has no SPDX SBOM attestation from ${IDENTITY}"
  retry verify_attestation slsaprovenance1 || fail "${IMAGE}@${DIGEST} has no SLSA provenance from ${IDENTITY}"
  echo "Verified the signature, SBOM, and provenance of ${IMAGE}@${DIGEST}"
}

tag() {
  refuse_existing_release
  crane tag "${IMAGE}@${DIGEST}" "$TAG"
  if [ "$LATEST" = true ]; then
    crane tag "${IMAGE}@${DIGEST}" latest
  fi
  echo "Published \`${IMAGE}:${TAG}\` at \`${DIGEST}\`" >>"$GITHUB_STEP_SUMMARY"
}

case "${1:-}" in
  preflight | push | sbom | sign | verify | tag) "$1" ;;
  *) fail "Unknown step '${1:-}'" ;;
esac
