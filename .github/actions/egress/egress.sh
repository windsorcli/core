#!/bin/bash

# Blocks and counts the outside connections and DNS names of a CI job. Use it
# on a Linux Docker host, after the workstation containers start. An outside
# connection goes to a host that is neither this host nor on the workstation
# network. An outside name is one that the DNS container does not know.
#
# The block has three sources:
#   nodes   Containers on the workstation network.
#   steps   Later bash steps of the job, with the programs that they start.
#   docker  The Docker daemon and containerd.
#
# The runner agent and the JavaScript actions keep their route out. A node that
# has no DNS server of its own asks for outside names through the Docker daemon.
#
# Usage:
#   egress.sh block   Start the block, send one outside request and one outside
#                     name from each source, and fail when one is not counted.
#                     Later counts leave out these requests.
#   egress.sh check   List each counted connection and name, send the test
#                     requests again, and end the block. Fail when a count is
#                     not zero or a test request is not counted.
#
# Environment:
#   EGRESS_SOURCES       Sources to block. Default: nodes steps docker.
#   EGRESS_NETWORK       Docker network of the nodes. Default: the one network of the DNS container.
#   EGRESS_DNS           DNS container on that network. Default: dns.test.
#   EGRESS_PROBE         Container that sends the requests of the nodes. Default: charts.test.
#   EGRESS_POD_CIDR      Cluster pod CIDR. Default: 10.244.0.0/16.
#   EGRESS_SERVICE_CIDR  Cluster service CIDR. Default: 10.96.0.0/12.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DNS_CONTAINER="${EGRESS_DNS:-dns.test}"
PROBE="${EGRESS_PROBE:-charts.test}"
POD_CIDR="${EGRESS_POD_CIDR:-10.244.0.0/16}"
SERVICE_CIDR="${EGRESS_SERVICE_CIDR:-10.96.0.0/12}"

TAG="windsor-egress"
read -ra SOURCES <<< "${EGRESS_SOURCES:-nodes steps docker}"
declare -A DNS_PORT=([nodes]=10530 [steps]=10531 [docker]=10532)
STATE="/run/$TAG"
DNS_LOG="$STATE/dns.log"
BASELINE="$STATE/baseline"
DNS_UNIT="$TAG-dns"

# TEST-NET-1 and the .example domain have no real hosts.
OUTSIDE_ADDRESS="192.0.2.1"
OUTSIDE_NAME="egress-probe.example"

die() {
  echo "::error::$*"
  exit 1
}

# Prints the cgroup of each running daemon, relative to the cgroup root.
daemon_cgroups() {
  local daemon pid
  for daemon in dockerd containerd; do
    pid="$(pidof -s "$daemon")" || continue
    sed -n 's|^0::/||p' "/proc/$pid/cgroup"
  done | sort -u
}

# Fills the filter chain of one source.
fill_chain() {
  local chain="$TAG-$1" cidr="$2"
  sudo iptables -N "$chain"
  sudo iptables -A "$chain" -d "$cidr" -j RETURN
  sudo iptables -A "$chain" ! -p tcp -m addrtype --dst-type LOCAL -j RETURN
  sudo iptables -A "$chain" -p tcp ! --dport 53 -m addrtype --dst-type LOCAL -j RETURN
  # Resets the connections that were open before the block.
  sudo iptables -A "$chain" -p tcp -m conntrack ! --ctstate NEW --ctdir ORIGINAL -j REJECT --reject-with tcp-reset
  sudo iptables -A "$chain" -m conntrack ! --ctstate NEW -j RETURN
  sudo iptables -A "$chain" -d "$POD_CIDR" -j REJECT
  sudo iptables -A "$chain" -d "$SERVICE_CIDR" -j REJECT
  sudo iptables -A "$chain" -j LOG --log-prefix "$chain: "
  sudo iptables -A "$chain" -j REJECT
}

# Sends the outside connections and the DNS queries of one source to the block.
# The remaining arguments are the iptables matches of the source.
hook_source() {
  local source="$1" cidr="$2" filter="$3" nat="$4"
  shift 4
  sudo iptables -I "$filter" "$@" -m comment --comment "$TAG" -j "$TAG-$source"
  sudo iptables -t nat -I "$nat" "$@" ! -d "$cidr" -p udp --dport 53 \
    -m comment --comment "$TAG" -j REDIRECT --to-ports "${DNS_PORT[$source]}"
}

# Deletes the tagged rules of one built-in chain, last rule first.
unhook() {
  local table="$1" chain="$2" n
  sudo iptables -t "$table" -S "$chain" \
    | awk -v tag="--comment $TAG " '$1 == "-A" {n++; if (index($0, tag)) print n}' | sort -rn \
    | while read -r n; do sudo iptables -t "$table" -D "$chain" "$n"; done
}

unblock() {
  local source
  unhook filter DOCKER-USER
  unhook filter OUTPUT
  unhook nat PREROUTING
  unhook nat OUTPUT
  for source in nodes steps docker; do
    sudo iptables -F "$TAG-$source" 2> /dev/null || continue
    sudo iptables -X "$TAG-$source"
  done
  sudo systemctl stop "$DNS_UNIT" 2> /dev/null || true
}

# Prints the number of outside connections of one source.
connections() {
  sudo iptables -L "$TAG-$1" -v -x -n | awk '$3 == "LOG" {print $1}'
}

# Prints the number of outside names of one source.
names() {
  awk -v source="$1" '$1 == source {n++} END {print n + 0}' "$DNS_LOG"
}

# Sends one outside connection and one outside name from a source. The nodes ask
# the DNS server in the second argument.
send_outside() {
  case "$1" in
    nodes)
      docker exec "$PROBE" nc -z -w 5 "$OUTSIDE_ADDRESS" 443
      docker exec "$PROBE" nslookup "nodes.$OUTSIDE_NAME" "$2"
      ;;
    steps)
      BASH_ENV="$HERE/enter.sh" bash -c "true < /dev/tcp/$OUTSIDE_ADDRESS/443"
      BASH_ENV="$HERE/enter.sh" bash -c "getent hosts steps.$OUTSIDE_NAME"
      ;;
    docker)
      docker pull "$OUTSIDE_ADDRESS/egress-probe"
      docker pull "docker.$OUTSIDE_NAME/egress-probe"
      ;;
  esac > /dev/null 2>&1 || true
}

# Fails when the block does not count the outside requests of a source. Takes
# the address of the DNS container.
test_block() {
  local source connections names
  for source in "${SOURCES[@]}"; do
    connections="$(connections "$source")"
    names="$(names "$source")"
    send_outside "$source" "$1"
    [ "$(connections "$source")" -gt "$connections" ] || die "The block does not count connections of source '$source'"
    [ "$(names "$source")" -gt "$names" ] || die "The block does not count DNS names of source '$source'"
  done
}

block() {
  local network="${EGRESS_NETWORK:-}" networks cidr bridge gateway dns source path cgroups

  if [ -n "$(ip -6 route show default)" ]; then
    die "The host has an IPv6 default route, and the block covers only IPv4"
  fi

  if [ -z "$network" ]; then
    networks="$(docker inspect -f '{{range $name, $_ := .NetworkSettings.Networks}}{{$name}} {{end}}' "$DNS_CONTAINER")"
    [ "$(wc -w <<< "$networks")" -eq 1 ] || die "$DNS_CONTAINER is on networks [${networks}]; set the network input"
    network="${networks% }"
  fi
  cidr="$(docker network inspect "$network" -f '{{(index .IPAM.Config 0).Subnet}}')"
  bridge="$(docker network inspect "$network" -f '{{index .Options "com.docker.network.bridge.name"}}')"
  bridge="${bridge:-br-$(docker network inspect "$network" -f '{{slice .Id 0 12}}')}"
  dns="$(docker inspect -f "{{(index .NetworkSettings.Networks \"$network\").IPAddress}}" "$DNS_CONTAINER")"
  gateway="$(ip -4 -o addr show dev "$bridge" primary | awk '{sub("/.*", "", $4); print $4; exit}')"
  [ -n "$gateway" ] || die "$bridge has no IPv4 address"
  cgroups="$(daemon_cgroups)"
  [ -n "$cgroups" ] || die "No Docker daemon runs on this host"

  unblock
  sudo mkdir -p "$STATE" "/sys/fs/cgroup/$TAG"
  sudo truncate -s 0 "$DNS_LOG"
  echo "$dns" | sudo tee "$STATE/dns" > /dev/null
  sudo systemd-run --quiet --collect --unit "$DNS_UNIT" /usr/bin/python3 -I "$HERE/dns.py" \
    "$dns" "$DNS_LOG" "nodes=$gateway:${DNS_PORT[nodes]}" "steps=127.0.0.1:${DNS_PORT[steps]}" \
    "docker=127.0.0.1:${DNS_PORT[docker]}"

  for source in "${SOURCES[@]}"; do
    fill_chain "$source" "$cidr"
    case "$source" in
      nodes) hook_source nodes "$cidr" DOCKER-USER PREROUTING -i "$bridge" ;;
      steps) hook_source steps "$cidr" OUTPUT OUTPUT -m cgroup --path "$TAG" ;;
      docker)
        while read -r path; do
          hook_source docker "$cidr" OUTPUT OUTPUT -m cgroup --path "$path"
        done <<< "$cgroups"
        ;;
      *) die "Unknown source '$source'" ;;
    esac
  done

  # Closes the upstream sockets that the DNS server opened before the block.
  docker restart -t 1 "$DNS_CONTAINER" > /dev/null

  docker exec "$PROBE" sh -c "for i in 1 2 3 4 5 6 7 8 9 10; do nc -z -w 5 $dns 53 && exit 0; sleep 1; done; exit 1" \
    || die "$PROBE has no route to $DNS_CONTAINER"
  docker exec "$PROBE" nslookup "$DNS_CONTAINER" "$dns" > /dev/null || die "$DNS_CONTAINER does not know its own name"
  test_block "$dns"

  for source in "${SOURCES[@]}"; do
    echo "$source $(connections "$source")"
  done | sudo tee "$BASELINE" > /dev/null
  sudo truncate -s 0 "$DNS_LOG"
  echo "$TAG: start" | sudo tee /dev/kmsg > /dev/null

  if [[ " ${SOURCES[*]} " == *" steps "* ]]; then
    if [ "${BASH_ENV:-}" != "$HERE/enter.sh" ]; then
      echo "EGRESS_BASH_ENV=${BASH_ENV:-}" >> "${GITHUB_ENV:-/dev/null}"
    fi
    echo "BASH_ENV=$HERE/enter.sh" >> "${GITHUB_ENV:-/dev/null}"
  fi
  echo "Blocked the outside route of: ${SOURCES[*]}. The nodes are on $network."
}

# Prints each outside connection since the block started, with its count.
list_connections() {
  sudo dmesg \
    | awk -v start="$TAG: start" 'index($0, start) {n = 0; next} {line[n++] = $0} END {for (i = 0; i < n; i++) print line[i]}' \
    | sed -n "s/.*$TAG-\([a-z]*\): .* SRC=\([^ ]*\) DST=\([^ ]*\) .* PROTO=\([^ ]*\)\(.* DPT=\([0-9]*\)\)\{0,1\}.*/\1 \2 -> \3 \4 \6/p" \
    | sort | uniq -c | sort -rn
}

check() {
  local source connections names failed=0 total=0
  for source in "${SOURCES[@]}"; do
    connections=$(($(connections "$source") - $(awk -v source="$source" '$1 == source {print $2}' "$BASELINE")))
    names="$(names "$source")"
    echo "$source: $connections outside connections, $names outside names"
    total=$((total + connections + names))
  done

  if [ "$total" -ne 0 ]; then
    failed=1
    echo "::error::The job opened a connection or asked for a DNS name outside the workstation network"
    echo "Connections:"
    list_connections
    echo "Names:"
    sort "$DNS_LOG" | uniq -c | sort -rn
  fi

  (test_block "$(cat "$STATE/dns")") || failed=1
  unblock
  if [[ " ${SOURCES[*]} " == *" steps "* ]]; then
    echo "BASH_ENV=${EGRESS_BASH_ENV:-}" >> "${GITHUB_ENV:-/dev/null}"
  fi
  exit "$failed"
}

case "${1:-}" in
  block) block ;;
  check) check ;;
  *)
    echo "Usage: $0 block|check" >&2
    exit 2
    ;;
esac
