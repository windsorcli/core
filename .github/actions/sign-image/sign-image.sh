#!/usr/bin/env bash
# Signs an image index and attests its SBOMs (`sign`), or fails when one or the provenance is missing (`verify`).
# `check-provenance` reports whether the index has provenance. Reads REPO, PINNED, IDENTITY, ISSUER, and for `sign` SYFT and an optional SBOM_DIR.
set -euo pipefail

SIGNATURE_TYPE=https://sigstore.dev/cosign/sign/v1
VERIFY_ARGS=(--certificate-identity "$IDENTITY" --certificate-oidc-issuer "$ISSUER")

fail() {
  echo "::error::$*" >&2
  exit 1
}

# The predicate type MUST be checked, because cosign before v3.1.6 accepts an attestation as a signature.
has_signature() {
  cosign verify "${VERIFY_ARGS[@]}" "${REPO}@${PINNED}" |
    jq -e --arg type "$SIGNATURE_TYPE" --arg digest "$PINNED" \
      'any(.[].critical; .type == $type and .image["docker-manifest-digest"] == $digest)' >/dev/null
}

has_sbom() {
  cosign verify-attestation "${VERIFY_ARGS[@]}" --type spdxjson "${REPO}@$1" >/dev/null
}

has_provenance() {
  cosign verify-attestation "${VERIFY_ARGS[@]}" --type slsaprovenance1 "${REPO}@${PINNED}" >/dev/null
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

# Prints "<name> <digest>" for each manifest that MUST have an SBOM attestation.
subjects() {
  local index arch manifest
  index=$(docker buildx imagetools inspect --raw "${REPO}@${PINNED}")
  echo "index ${PINNED}"
  for arch in amd64 arm64; do
    manifest=$(jq -r --arg a "$arch" '.manifests[] | select(.platform.os == "linux" and .platform.architecture == $a) | .digest' <<<"$index")
    [ -n "$manifest" ] || fail "${REPO}@${PINNED} has no ${arch} manifest"
    echo "${arch} ${manifest}"
  done
}

# Writes an SPDX SBOM that lists each arch manifest of the index, because syft scans one platform of an index.
index_sbom() {
  local file=$1 list=$2
  jq -n --arg repo "$REPO" --arg index "$PINNED" --arg list "$list" --arg created "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '
    def id: "SPDXRef-Package-" + sub(":"; "-");
    def package: {name: ., SPDXID: id, versionInfo: ., downloadLocation: "NOASSERTION", filesAnalyzed: false, primaryPackagePurpose: "CONTAINER"};
    [$list | split("\n")[] | split(" ") | select(.[0] != "index") | .[1]] as $arches
    | {
        spdxVersion: "SPDX-2.3",
        dataLicense: "CC0-1.0",
        SPDXID: "SPDXRef-DOCUMENT",
        name: "sbom-\($index)",
        documentNamespace: "https://spdx.org/spdxdocs/\($repo)/\($index)",
        creationInfo: {created: $created, creators: ["Tool: sign-image"]},
        packages: [$index, $arches[] | package],
        relationships: (
          [{spdxElementId: "SPDXRef-DOCUMENT", relationshipType: "DESCRIBES", relatedSpdxElement: ($index | id)}]
          + [$arches[] | {spdxElementId: ($index | id), relationshipType: "VARIANT_OF", relatedSpdxElement: id}])
      }' >"$file"
}

check_provenance() {
  if retry has_provenance; then
    echo "${REPO}@${PINNED} has provenance. Skipping it."
  else
    echo "missing=true" >>"$GITHUB_OUTPUT"
  fi
}

# Waits for the registry to serve the signature, because a write from a stale referrers index drops it.
sign() {
  local list name digest sbom
  retry has_provenance || fail "${REPO}@${PINNED} has no SLSA provenance from ${IDENTITY}"
  if retry has_signature; then
    echo "${REPO}@${PINNED} is signed. Skipping the signature."
  else
    cosign sign --yes "${REPO}@${PINNED}"
    retry has_signature || fail "${REPO}@${PINNED} has no image signature from ${IDENTITY}"
  fi
  list=$(subjects)
  SBOM_DIR=${SBOM_DIR:-$(mktemp -d)}
  mkdir -p "$SBOM_DIR"
  while read -r name digest <&3; do
    if retry has_sbom "$digest"; then
      echo "${REPO}@${digest} has an SBOM attestation. Skipping it."
      continue
    fi
    sbom="${SBOM_DIR}/${name}.spdx.json"
    if [ ! -f "$sbom" ]; then
      if [ "$name" = index ]; then
        index_sbom "$sbom" "$list"
      else
        "$SYFT" scan "registry:${REPO}@${digest}" -o "spdx-json=${sbom}"
      fi
    fi
    cosign attest --yes --type spdxjson --predicate "$sbom" "${REPO}@${digest}"
  done 3<<<"$list"
}

verify() {
  local list name digest
  retry has_signature || fail "${REPO}@${PINNED} has no image signature from ${IDENTITY}"
  list=$(subjects)
  while read -r name digest <&3; do
    retry has_sbom "$digest" || fail "${REPO}@${digest} (${name}) has no SPDX SBOM attestation from ${IDENTITY}"
  done 3<<<"$list"
  retry has_provenance || fail "${REPO}@${PINNED} has no SLSA provenance from ${IDENTITY}"
  echo "Verified the signature, provenance, and SBOM attestations of ${REPO}@${PINNED}"
}

case "${1:-}" in
  check-provenance) check_provenance ;;
  sign | verify) "$1" ;;
  *) fail "Unknown mode '${1:-}'" ;;
esac
