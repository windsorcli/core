#!/usr/bin/env bash
# Signs an image index and attests its SBOMs (`sign`), or fails when one is missing (`verify`).
# Reads REPO, PINNED, IDENTITY, ISSUER, SBOM_INDEX, and for `sign` SYFT and an optional SBOM_DIR.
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
  if [ "${SBOM_INDEX:-true}" = true ]; then
    echo "index ${PINNED}"
  fi
  for arch in amd64 arm64; do
    manifest=$(jq -r --arg a "$arch" '.manifests[] | select(.platform.os == "linux" and .platform.architecture == $a) | .digest' <<<"$index")
    [ -n "$manifest" ] || fail "${REPO}@${PINNED} has no ${arch} manifest"
    echo "${arch} ${manifest}"
  done
}

# Waits for the registry to serve the signature, because a write from a stale referrers index drops it.
sign() {
  local list name digest sbom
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
      "$SYFT" scan "registry:${REPO}@${digest}" -o "spdx-json=${sbom}"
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
  echo "Verified the signature and SBOM attestations of ${REPO}@${PINNED}"
}

case "${1:-}" in
  sign | verify) "$1" ;;
  *) fail "Unknown mode '${1:-}'" ;;
esac
