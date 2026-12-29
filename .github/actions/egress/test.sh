#!/bin/bash

# Requires egress.sh to pass when nothing goes outside, and to fail for one
# outside request from each source. Run it after the workstation containers start.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROBE="${EGRESS_PROBE:-charts.test}"
DNS_CONTAINER="${EGRESS_DNS:-dns.test}"
ADDRESS="192.0.2.10"
NAME="outside.example"

LOG="$(mktemp)"
export GITHUB_ENV=/dev/null
network="$(docker inspect -f '{{range $name, $_ := .NetworkSettings.Networks}}{{$name}} {{end}}' "$DNS_CONTAINER" | awk '{print $1}')"
dns="$(docker inspect -f "{{(index .NetworkSettings.Networks \"$network\").IPAddress}}" "$DNS_CONTAINER")"
image="$(docker inspect -f '{{.Image}}' "$PROBE")"

# Runs one command in a new container on the workstation network.
node() {
  docker run --rm --network "$network" --dns "$dns" --entrypoint "$1" "$image" "${@:2}"
}

# Asks windsor to read a blueprint from a registry, as a job step does.
windsor_step() {
  # shellcheck disable=SC2016
  BASH_ENV="$HERE/enter.sh" bash -c '
    cd "$(mktemp -d)"
    git init -q
    windsor init egress --blueprint "oci://$1/blueprint:v1"
  ' step "$1"
}

# Blocks, runs a command, and requires the result of `check`. The first argument
# is the start of the line that `check` MUST print, or "pass".
round() {
  local want="$1" title="$2" got
  shift 2
  echo "::group::$title"
  "$HERE/egress.sh" block
  timeout 60 bash -c "$(declare -f node windsor_step); $(declare -p HERE network dns image); \"\$@\"" run "$@" || true
  if "$HERE/egress.sh" check > "$LOG" 2>&1; then got=pass; else got=fail; fi
  sed 's/^::error::/error: /' "$LOG"
  echo "::endgroup::"

  if [ "$want" = pass ] && [ "$got" != pass ]; then
    echo "::error::$title: check failed"
    exit 1
  fi
  if [ "$want" != pass ] && { [ "$got" = pass ] || ! grep -qE "^$want" "$LOG"; }; then
    echo "::error::$title: check did not report the request"
    exit 1
  fi
  echo "ok: $title"
}

# Requires the BASH_ENV of the job to apply during the block and after it.
keep_bash_env() {
  local prior vars got
  prior="$(mktemp)"
  vars="$(mktemp)"
  echo "PRIOR=kept" > "$prior"
  BASH_ENV="$prior" GITHUB_ENV="$vars" "$HERE/egress.sh" block
  # shellcheck disable=SC1090,SC2016
  got="$(set -a; . "$vars"; bash -c 'echo "$PRIOR $(cat /proc/self/cgroup)"')"
  # shellcheck source=/dev/null
  (set -a; . "$vars"; GITHUB_ENV="$vars" "$HERE/egress.sh" check)
  if [ "$got" != "kept 0::/windsor-egress" ] || [ "$(tail -1 "$vars")" != "BASH_ENV=$prior" ]; then
    echo "::error::The block does not keep the BASH_ENV of the job: $got"
    exit 1
  fi
  echo "ok: The block keeps the BASH_ENV of the job"
}

keep_bash_env
round pass "Nothing outside" node nslookup "$DNS_CONTAINER"
round "nodes: [1-9][0-9]* outside connections" "A node connects to an address" node nc -z -w 5 "$ADDRESS" 443
round "nodes: 0 outside connections, [1-9]" "A node asks for a name" node nslookup "$NAME"
round "steps: [1-9][0-9]* outside connections" "windsor connects to an address" windsor_step "$ADDRESS"
round "steps: 0 outside connections, [1-9]" "windsor asks for a name" windsor_step "$NAME"
round "docker: [1-9][0-9]* outside connections" "The Docker daemon connects to an address" docker pull "$ADDRESS/image:v1"
round "docker: 0 outside connections, [1-9]" "The Docker daemon asks for a name" docker pull "$NAME/image:v1"
