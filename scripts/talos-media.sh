#!/usr/bin/env bash
# Generate the artifact tags for the Talos media that core downloads or installs:
#
#   - a type=file tag above each download URL, with the SHA-256 of the file
#   - the talos_installer block of each Talos platform facet, which names its installer images
#   - the talos_storage_installer block of option-storage.yaml, which names the installer
#     with the storage extensions, per platform and storage driver
#
# The blocks are the regions between their BEGIN and END lines.
#
#   scripts/talos-media.sh           write the blocks and the file tags
#   scripts/talos-media.sh --check   verify them with no download, and fail on an untagged download (CI)
#   scripts/talos-media.sh --verify  run --check, then stream each file and compare its SHA-256 (CI)
#
# The Talos version is the talos_image_tag of the talos config entry that has no `when:` in
# config-talos.yaml. The schematic IDs come from talos_base and csi_extensions in the facets.
# A file keeps the SHA-256 of its tag while the URL is the same. Files are streamed, not saved.

set -euo pipefail

MODE="${1:-}"
case "$MODE" in
  "" | --check | --verify) ;;
  *) echo "usage: scripts/talos-media.sh [--check|--verify]" >&2; exit 2 ;;
esac

cd "$(dirname "$0")/.."

FACETS_DIR="contexts/_template/facets"
CONFIG="$FACETS_DIR/config-talos.yaml"
STORAGE="$FACETS_DIR/option-storage.yaml"
FACTORY="factory.talos.dev"
RELEASES="https://github.com/siderolabs/talos/releases/download"
EXTENSIONS='(ova|iso|qcow2|raw|img|vmdk|vhd|vhdx|tar|tgz|zip|xz|gz|zst|bz2|json|ya?ml)'

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0

die() { echo "error: $*" >&2; exit 1; }

# fail <message> -> report a fault and continue
fail() { echo "error: $*" >&2; failed=1; }

# ---------------------------------------------------------------------------------------------
# Versions and schematic IDs
# ---------------------------------------------------------------------------------------------

version=$(yq '.config[] | select(.name == "talos" and has("when") == false) | .value.talos_image_tag' "$CONFIG")
[[ "$version" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "no talos_image_tag pin in $CONFIG"

# base <platform> -> talos_base of the platform facet as JSON
base() {
  yq -o=json -I=0 '[.config[]? | select(.name == "talos_base") | .value][0]' "$FACETS_DIR/platform-$1.yaml"
}

# schematic <talos_base JSON> <extension JSON list> -> the ID, as talos_schematics computes it
schematic() {
  jq -nj --argjson base "$1" --argjson extra "$2" '
    def dedupe: reduce .[] as $item ([]; if index([$item]) then . else . + [$item] end);
    def lines($indent): map($indent + "- " + . + "\n") | add // "";
    ($base.kernel_args // []) as $args
    | (($base.extensions // []) + $extra | dedupe) as $extensions
    | if ($args + $extensions | length) == 0 then "customization: {}\n" else
        "customization:\n"
        + (if ($args | length) > 0 then "    extraKernelArgs:\n" + ($args | lines("        ")) else "" end)
        + (if ($extensions | length) > 0 then
            "    systemExtensions:\n        officialExtensions:\n" + ($extensions | lines("            "))
          else "" end)
      end' | shasum -a 256 | cut -d' ' -f1
}

stock=$(schematic null '[]')
vsphere_base=$(base vsphere)
proxmox_base=$(base proxmox)
hyperv_base=$(base hyperv)
vsphere_id=$(schematic "$vsphere_base" '[]')
proxmox_id=$(schematic "$proxmox_base" '[]')
hyperv_id=$(schematic "$hyperv_base" '[]')
storage=$(yq -o=json -I=0 '[.config[]? | select(.name == "talos_common") | .value.csi_extensions][0]' "$CONFIG")
[ "$(jq 'length' <<<"$storage")" -gt 0 ] || die "no csi_extensions in $CONFIG"

# ---------------------------------------------------------------------------------------------
# Installer blocks
# ---------------------------------------------------------------------------------------------

# installer_entry <when or ""> <installer/id>... -> one talos_installer entry, named $ENTRY when set
installer_entry() {
  local when="$1" image
  shift
  echo "  - name: ${ENTRY:-talos_installer}"
  [ -z "$when" ] || echo "    when: $when"
  echo "    value:"
  for image in "$@"; do
    echo "      # artifact: type=image name=$FACTORY/$image"
  done
  echo "      tag: \"$version\""
}

# storage_entry <when> <installer> <talos_base JSON> -> one talos_storage_installer entry per storage driver
storage_entry() {
  local when="$1" installer="$2" base="$3" driver id
  for driver in $(jq -r 'keys_unsorted[]' <<<"$storage"); do
    id=$(schematic "$base" "$(jq -c --arg driver "$driver" '.[$driver]' <<<"$storage")")
    echo "  - name: talos_storage_installer"
    echo "    when: >-"
    echo "      $when && talos_common.storage_driver == '$driver'"
    echo "      && len(talos_common.extensions ?? []) == len(talos_common.storage_extensions ?? [])"
    echo "    value:"
    echo "      # artifact: type=image"
    echo "      image: \"$FACTORY/$installer/$id:$version\""
  done
}

installers() {
  case "$1" in
    aws) installer_entry "cluster.driver == 'talos'" "metal-installer/$stock" ;;
    hetzner) installer_entry "" "hcloud-installer/$stock" ;;
    hyperv) installer_entry "" "installer/$hyperv_id" "metal-installer/$hyperv_id" ;;
    incus)
      ENTRY=talos_installer_lan installer_entry "(incus.network ?? 'lan') != 'nat'" "nocloud-installer/$stock"
      ENTRY=talos_installer_nat installer_entry "(incus.network ?? 'lan') == 'nat'" "metal-installer/$stock"
      ;;
    metal) installer_entry "" "metal-installer/$stock" ;;
    nutanix) installer_entry "" "installer/$stock" "metal-installer/$stock" ;;
    proxmox) installer_entry "" "nocloud-installer/$proxmox_id" ;;
    vsphere) installer_entry "" "vmware-installer/$vsphere_id" ;;
  esac
}

storage_installers() {
  storage_entry "platform == 'vsphere'" vmware-installer "$vsphere_base"
  storage_entry "platform == 'proxmox'" nocloud-installer "$proxmox_base"
  storage_entry "platform == 'hyperv'" installer "$hyperv_base"
  storage_entry "platform == 'incus' && (incus.network ?? 'lan') != 'nat'" nocloud-installer null
  storage_entry "(platform in ['aws', 'hetzner', 'metal', 'nutanix'] || (platform == 'incus' && (incus.network ?? 'lan') == 'nat'))" installer null
}

# region <file> <block name> <content file> -> write the region, or compare it under --check
region() {
  local file="$1" name="$2" content="$3"
  local begin="  # BEGIN $name: generated by task talos:media. Do not edit." end="  # END $name"
  [ "$(grep -cxF "$begin" "$file")" = 1 ] && [ "$(grep -cxF "$end" "$file")" = 1 ] \
    || { fail "$file needs one BEGIN $name line and one END $name line"; return; }
  awk -v begin="$begin" -v end="$end" -v content="$content" '
    $0 == begin { print; while ((getline line < content) > 0) print line; skip = 1; next }
    $0 == end { skip = 0 }
    !skip { print }
  ' "$file" > "$work/region"
  if [ -z "$MODE" ]; then
    cat "$work/region" > "$file"
  elif ! diff -u "$file" "$work/region" >&2; then
    fail "the $name block in $file is out of date. Run task talos:media."
  fi
}

for platform in aws hetzner hyperv incus metal nutanix proxmox vsphere; do
  installers "$platform" > "$work/content"
  region "$FACETS_DIR/platform-$platform.yaml" talos_installer "$work/content"
done
storage_installers > "$work/content"
region "$STORAGE" talos_storage_installer "$work/content"

# ---------------------------------------------------------------------------------------------
# File tags
# ---------------------------------------------------------------------------------------------

# Each download as "<file> <tab> <pattern of the tagged line> <tab> <URL>...".
downloads() {
  local image="https://$FACTORY/image" yaml="\"[$]\\{'https://factory"
  printf '%s\t%s\t%s\n' \
    "$FACETS_DIR/platform-vsphere.yaml" "image_url: $yaml" "$image/$vsphere_id/$version/vmware-amd64.ova" \
    "$FACETS_DIR/platform-hyperv.yaml" "image_url: $yaml" "$image/$hyperv_id/$version/metal-amd64.iso" \
    "$FACETS_DIR/platform-proxmox.yaml" "url: $yaml" "$image/$proxmox_id/$version/nocloud-amd64.qcow2 $image/$proxmox_id/$version/nocloud-arm64.qcow2" \
    "terraform/compute/hcloud/main.tf" 'image_url *= *"https://factory' "$image/$stock/$version/hcloud-arm64.raw.xz $image/$stock/$version/hcloud-amd64.raw.xz" \
    "terraform/compute/nutanix/main.tf" 'iso_url *= *coalesce' "$RELEASES/$version/metal-amd64.iso" \
    "terraform/compute/aws-ec2/main.tf" 'url *= *"https://github' "$RELEASES/$version/cloud-images.json"
}

# scanned_files -> the facets and Terraform files that can hold a download URL
scanned_files() {
  ls "$FACETS_DIR"/*.yaml
  find terraform -name '*.tf' -not -path '*/.terraform/*' -not -path '*/test/*' -not -path '*/tests/*' | sort
}

# file_tags <file> -> "<line> <tagged line> <url> <sha256>" for each type=file tag in the file
file_tags() {
  awk '
    /^[[:space:]]*(#|\/\/)[[:space:]]*artifact:.*type=file/ {
      url = "-"; sha = "-"
      for (i = 1; i <= NF; i++) {
        if ($i ~ /^url=/) url = substr($i, 5)
        if ($i ~ /^sha256=/) sha = substr($i, 8)
      }
      n++; at[n] = NR; urls[n] = url; shas[n] = sha; next
    }
    /^[[:space:]]*(#|\/\/|$)/ { next }
    { for (i = 1; i <= n; i++) print at[i], NR, urls[i], shas[i]; n = 0 }
  ' "$1"
}

# anchor_line <file> <pattern> -> the number of the one line that starts with the pattern
anchor_line() {
  local lines
  lines=$(PATTERN="^[[:space:]]*$2" awk '$0 ~ ENVIRON["PATTERN"] { print NR }' "$1")
  [[ "$lines" =~ ^[0-9]+$ ]] || die "$1 needs one line that matches $2"
  echo "$lines"
}

# digest <url> -> the SHA-256 of the file, or nothing when the download fails
digest() {
  local attempt sha
  for attempt in 1 2 3; do
    if sha=$(curl -fsSL --connect-timeout 30 --speed-limit 10000 --speed-time 120 "$1" | shasum -a 256); then
      echo "${sha%% *}"
      return 0
    fi
    sleep $((attempt * 5))
  done
  echo "error: cannot download $1" >&2
}

# stream <url list file> -> write "<url> <sha256>" lines to $work/digests
stream() {
  export -f digest
  # shellcheck disable=SC2016
  sort -u "$1" | tr '\n' '\0' \
    | xargs -0 -n 1 -P 4 bash -c 'set -o pipefail; sha=$(digest "$1"); [ -z "$sha" ] || echo "$1 $sha"' _ > "$work/digests"
}

# digest_of <url> -> the streamed SHA-256, or nothing
digest_of() { awk -v url="$1" '$1 == url { print $2 }' "$work/digests"; }

# tag_line <url> <sha256> -> the tag comment
tag_line() { echo "# artifact: type=file url=$1 sha256=$2"; }

# The expected tags as "<file> <line> <url> <sha256 of the current tag or ->".
: > "$work/expected"
while IFS=$'\t' read -r file pattern urls; do
  line=$(anchor_line "$file" "$pattern")
  file_tags "$file" | awk -v line="$line" '$2 == line { print $3, $4 }' > "$work/current"
  for url in $urls; do
    sha=$(awk -v url="$url" '$1 == url && $2 ~ /^[0-9a-f]+$/ && length($2) == 64 { print $2; exit }' "$work/current")
    echo "$file $line $url ${sha:--}" >> "$work/expected"
  done
  if [ -n "$MODE" ]; then
    while read -r url _; do
      [[ " $urls " == *" $url "* ]] || fail "$file:$line: the tag URL $url is not the URL this line downloads"
    done < "$work/current"
  fi
done < <(downloads)

if [ -z "$MODE" ]; then
  awk '$4 == "-" { print $3 }' "$work/expected" > "$work/urls"
  stream "$work/urls"
  while IFS= read -r file; do
    : > "$work/tags"
    while read -r _ line url sha; do
      [ "$sha" != "-" ] || sha=$(digest_of "$url")
      [ -n "$sha" ] || die "no SHA-256 for $url"
      echo "$line $(tag_line "$url" "$sha")" >> "$work/tags"
    done < <(awk -v file="$file" '$1 == file' "$work/expected")
    # Replace the file tags above each tagged line.
    awk -v tags="$work/tags" '
      BEGIN { while ((getline entry < tags) > 0) { at = entry + 0; sub(/^[0-9]+ /, "", entry); new[at] = new[at] entry "\n" } }
      /^[[:space:]]*(#|\/\/)[[:space:]]*artifact:.*type=file/ { held = held $0 "\n"; next }
      NR in new {
        match($0, /^[[:space:]]*/); indent = substr($0, 1, RLENGTH)
        count = split(new[NR], entries, "\n")
        for (i = 1; i < count; i++) print indent entries[i]
        held = ""; print; next
      }
      { printf "%s", held; held = ""; print }
      END { printf "%s", held }
    ' "$file" > "$work/file"
    cat "$work/file" > "$file"
  done < <(awk '{ print $1 }' "$work/expected" | sort -u)
  echo "wrote the Talos media tags"
  exit "$failed"
fi

while read -r file line url sha; do
  [ "$sha" != "-" ] || fail "$file:$line: no type=file tag with a sha256 for $url"
done < "$work/expected"

# untagged <file> -> "<line>" for each download URL with no type=file tag above or on its line
untagged() {
  EXT="$EXTENSIONS" awk '
    function indent(text) { match(text, /^[[:space:]]*/); return RLENGTH }
    BEGIN {
      ext = "\\." ENVIRON["EXT"]
      quote = "[\"\047]"
      token = "https?://[^[:space:]\"\047<>)]*"
    }
    heredoc != "" { if ($1 == heredoc) heredoc = ""; next }
    block >= 0 && ($0 ~ /^[[:space:]]*$/ || indent($0) > block) { next }
    { block = -1 }
    /artifact:.*type=file/ { tagged = 1 }
    /^[[:space:]]*(#|\/\/|$)/ { next }
    /^[[:space:]]*(-[[:space:]]+)?(description|message|error_message)[[:space:]]*[:=]/ {
      if (match($0, /<<-?[A-Za-z_]+/)) { heredoc = substr($0, RSTART, RLENGTH); gsub(/[<-]/, "", heredoc) }
      else if ($0 ~ /[>|][+-]?[[:space:]]*$/) block = indent($0)
      tagged = 0; next
    }
    {
      text = $0
      if (FILENAME ~ /\.tf$/) gsub(/\$\{[^{}]*\}/, "X", text)
      found = text ~ (token "(/releases/download/|factory\\.talos\\.dev/image/)")
      # A URL that ends in a file name, or a concatenation whose last string does.
      found = found || text ~ (token ext "([?#][^[:space:]\"\047]*)?($|[[:space:]\"\047)},\\]])")
      found = found || text ~ ("https?://[^\"\047]*" quote "[[:space:]]*\\+.*" ext quote "[[:space:])}\"\047]*$")
      if (found && !tagged && $0 !~ /(#|\/\/)[[:space:]]*artifact:.*type=file/) print FNR
      tagged = 0
    }
  ' block=-1 "$1"
}

for file in $(scanned_files); do
  for line in $(untagged "$file"); do
    grep -qF "$file $line " "$work/expected" \
      || fail "$file:$line: a download URL with no type=file tag. Add one above the line."
  done
done

if [ "$MODE" = "--check" ]; then
  [ "$failed" = 0 ] || exit 1
  echo "the Talos media tags are current"
  exit 0
fi

# Every expected download, and every other type=file tag.
for file in $(scanned_files); do
  file_tags "$file" | while read -r _ line url sha; do
    grep -q "^$file $line " "$work/expected" || echo "$file $line $url $sha"
  done
done > "$work/other"
cat "$work/expected" "$work/other" > "$work/all"
awk '{ print $3 }' "$work/all" > "$work/urls"
stream "$work/urls"

while read -r file line url sha; do
  actual=$(digest_of "$url")
  if [ -z "$actual" ]; then
    fail "$file:$line: cannot download $url"
  elif [ "$actual" != "$sha" ]; then
    fail "$file:$line: the file needs this tag:"
    tag_line "$url" "$actual" >&2
  fi
done < "$work/all"

[ "$failed" = 0 ] || exit 1
echo "each type=file tag matches its file"
