#!/bin/sh
# Replaces outdated pods of the OnDelete io-engine DaemonSet one node at a time.
# Exits 0 when every pod runs the newest revision; otherwise waits until the Job deadline.
set -eu

ns=system-csi
ds=openebs-io-engine
ha_ds=openebs-agent-ha-node
api=/api/v1/namespaces/system-csi/services/openebs-api-rest:8081/proxy/v0
cordon_label=io-engine-roll
drain_label=io-engine-roll-drain
ana_label=openebs.io/csi-node.nvme-ana
poll=30
drain_timeout=900
settle=60

held=""
last_note=""

# shellcheck disable=SC2016
jq_defs='
def ready: any(.status.conditions[]?; .type == "Ready" and .status == "True");
def touches($n): .spec.target.node == $n or .state.target.node == $n
  or any(.state.replica_topology[]?; .node == $n);
def healthy: .state.status == "Online" and
  ([.state.replica_topology[]? | select(.state == "Online" and (."child-status" // "Online") == "Online")]
    | length) >= .spec.num_replicas;
def held_labels($c; $d): (.spec.cordondrainstate // {}) | to_entries[] | .value
  | (.cordonlabels // []) + (.drainlabels // []) | .[] | select(. == $c or . == $d);
'

log() { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"; }

# Logs a wait reason only when it differs from the previous one.
note() {
  if [ "$*" != "$last_note" ]; then
    log "$*"
    last_note=$*
  fi
}

fail() {
  log "$*" >&2
  exit 1
}

# Sleeps in the background so a TERM from the Job deadline interrupts the wait.
pause() {
  sleep "$1" &
  wait $!
}

# Bounds each call without --request-timeout, which would add a query parameter to REST calls.
kc() { timeout 45 kubectl "$@"; }

# Runs a kubectl read, retrying transient API errors.
fetch() {
  tries=0
  until fetched=$(kc "$@"); do
    tries=$((tries + 1))
    [ "$tries" -lt 5 ] || return 1
    pause 5
  done
  printf '%s\n' "$fetched"
}

rest_get() { fetch get --raw "$api/$1"; }
rest_put() { kc replace --raw "$api/$1" -f /dev/null >/dev/null; }
rest_delete() { kc delete --raw "$api/$1" >/dev/null; }

# Removes this job's cordon and drain labels from storage node $1.
release() {
  rel_node=$(rest_get "nodes/$1") || return 1
  for rel_label in $(printf '%s' "$rel_node" |
    jq -r --arg c "$cordon_label" --arg d "$drain_label" "$jq_defs held_labels(\$c; \$d)"); do
    log "removing $rel_label from storage node $1"
    rest_delete "nodes/$1/cordon/$rel_label" || return 1
  done
}

# Removes labels left on any storage node by a run that was killed.
release_all() {
  all_nodes=$(rest_get nodes) || fail "cannot list storage nodes"
  for stale in $(printf '%s' "$all_nodes" |
    jq -r --arg c "$cordon_label" --arg d "$drain_label" \
      "$jq_defs [.[] | select([held_labels(\$c; \$d)] | length > 0) | .id] | unique | .[]"); do
    release "$stale" || fail "cannot release storage node $stale"
  done
}

on_exit() {
  if [ -n "$held" ]; then
    release "$held" || log "cannot release storage node $held; the next run retries" >&2
    held=""
  fi
}
trap on_exit EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

pods_ready() {
  fetch -n "$ns" get pods -l "$1" -o json |
    jq -e "$jq_defs"'(.items | length) > 0 and all(.items[]; ready)' >/dev/null
}

control_plane_ready() {
  pods_ready app=agent-core && pods_ready app=api-rest && pods_ready app=etcd
}

# True when node $1 runs a Ready io-engine pod of revision $hash.
pod_updated() {
  fetch -n "$ns" get pods -l "$selector" --field-selector "spec.nodeName=$1" -o json |
    jq -e --arg h "$hash" "$jq_defs"'any(.items[];
      .metadata.labels["controller-revision-hash"] == $h and ready)' >/dev/null
}

node_online() {
  rest_get "nodes/$1" | jq -e '.state.status == "Online"' >/dev/null
}

# True when moving the volume targets off node $1 can complete and is safe for every frontend.
drainable() {
  ha=$(fetch -n "$ns" get daemonset "$ha_ds" --ignore-not-found -o name) ||
    fail "cannot read DaemonSet $ha_ds"
  if [ -z "$ha" ]; then
    log "the HA node agent is not installed, so $1 restarts without a drain"
    return 1
  fi
  online=$(rest_get nodes | jq -e '[.[] | select(.state.status == "Online")] | length') ||
    fail "cannot list storage nodes"
  if [ "$online" -lt 2 ]; then
    log "no other storage node is Online, so $1 restarts without a drain"
    return 1
  fi
  ana_off=$(fetch get nodes -l "$ana_label=false" -o json | jq -ce '[.items[].metadata.name]') ||
    fail "cannot list nodes labelled $ana_label=false"
  vols=$(rest_get 'volumes?max_entries=0') || fail "cannot list volumes"
  no_ana=$(printf '%s' "$vols" | jq -er --arg n "$1" --argjson off "$ana_off" '
    [.entries[] | select(.spec.target.node == $n)
      | .spec.target.frontend_nodes[]?.name | select(IN($off[]))] | unique | join(" ")') ||
    fail "cannot read volume targets"
  if [ -n "$no_ana" ]; then
    log "frontend nodes without NVMe ANA ($no_ana) use targets on $1, so it restarts without a drain"
    return 1
  fi
}

# Drains storage node $1 and waits for the drain to finish.
drain() {
  waited=0
  while :; do
    state=$(rest_get "nodes/$1" | jq -r --arg d "$drain_label" '
      (.spec.cordondrainstate // {}) | to_entries[]
      | select(any(.value.drainlabels[]?; . == $d)) | .key')
    case $state in
      drainedstate) return 0 ;;
      drainingstate) note "waiting for storage node $1 to drain" ;;
      *) rest_put "nodes/$1/drain/$drain_label" || true ;;
    esac
    [ "$waited" -lt "$drain_timeout" ] || return 1
    pause 10
    waited=$((waited + 10))
  done
}

# Replaces pod $2 on node $1. With $3 set to "gated", cordons and drains the storage node first.
roll() {
  last_note=""
  if [ "$3" = gated ]; then
    held=$1
    rest_put "nodes/$1/cordon/$cordon_label" || fail "cannot cordon storage node $1"
    if drainable "$1"; then
      log "draining storage node $1"
      drain "$1" || fail "storage node $1 did not drain within $drain_timeout seconds"
    fi
  fi
  log "deleting $2 on $1 for revision $hash"
  kc -n "$ns" delete pod "$2" --ignore-not-found --wait=false
  until pod_updated "$1"; do
    note "waiting for a Ready $ds pod of revision $hash on $1"
    pause 10
  done
  until node_online "$1"; do
    note "waiting for storage node $1 to be Online"
    pause 10
  done
  if [ -n "$held" ]; then
    release "$1" || fail "cannot release storage node $1"
    held=""
  fi
  log "$1 runs revision $hash"
}

release_all

while :; do
  ds_json=$(fetch -n "$ns" get daemonset "$ds" -o json) || fail "cannot read DaemonSet $ds"
  if ! printf '%s' "$ds_json" | jq -e '.status.observedGeneration == .metadata.generation' >/dev/null; then
    note "waiting for the DaemonSet controller to observe $ds"
    pause "$poll"
    continue
  fi
  uid=$(printf '%s' "$ds_json" | jq -r .metadata.uid)
  desired=$(printf '%s' "$ds_json" | jq -r '.status.desiredNumberScheduled // 0')
  selector=$(printf '%s' "$ds_json" |
    jq -r '.spec.selector.matchLabels | to_entries | map("\(.key)=\(.value)") | join(",")')
  revisions=$(fetch -n "$ns" get controllerrevisions -o json) || fail "cannot list ControllerRevisions"
  hash=$(printf '%s' "$revisions" | jq -r --arg uid "$uid" '
    [.items[] | select(any(.metadata.ownerReferences[]?; .uid == $uid))]
    | max_by(.revision) | .metadata.labels["controller-revision-hash"] // empty')
  [ -n "$hash" ] || fail "no ControllerRevision found for $ds"

  pods=$(fetch -n "$ns" get pods -l "$selector" -o json) || fail "cannot list $ds pods"
  outdated=$(printf '%s' "$pods" | jq -c --arg h "$hash" '
    [.items[] | select(.metadata.labels["controller-revision-hash"] != $h)]')
  if [ "$outdated" = "[]" ]; then
    log "every $ds pod runs revision $hash"
    exit 0
  fi

  if ! control_plane_ready; then
    note "waiting for the agent-core, api-rest and etcd pods to be Ready"
    pause "$poll"
    continue
  fi

  # An outdated pod that is not Ready goes first, since replacing it takes nothing offline.
  unready=$(printf '%s' "$outdated" | jq -c "$jq_defs"'first(.[] | select(ready | not)) // empty')
  if [ -n "$unready" ]; then
    pod=$(printf '%s' "$unready" | jq -r .metadata.name)
    node=$(printf '%s' "$unready" | jq -r '.spec.nodeName // empty')
    log "$pod is not Ready, so it is replaced without the volume checks"
    if [ -z "$node" ]; then
      kc -n "$ns" delete pod "$pod" --ignore-not-found --wait=false
      pause "$poll"
    else
      roll "$node" "$pod" ungated
    fi
    continue
  fi

  others=$(printf '%s' "$pods" | jq -er --argjson d "$desired" "$jq_defs"'
    [.items[] | select(ready | not) | .metadata.name] as $unready
    | if (.items | length) < $d then "\($d - (.items | length)) missing"
      else $unready | join(" ") end') || fail "cannot read $ds pods"
  if [ -n "$others" ]; then
    note "waiting for $ds pods to be Ready: $others"
    pause "$poll"
    continue
  fi

  # Picks the first outdated pod whose node holds no target or replica of an unhealthy volume.
  if ! rest_get 'volumes?max_entries=0' >/tmp/volumes.json ||
    ! decision=$(printf '%s' "$outdated" | jq -c --slurpfile v /tmp/volumes.json "$jq_defs"'
      [$v[0].entries[] | select(healthy | not)] as $bad
      | (first(.[] | .spec.nodeName as $n | select(all($bad[]; touches($n) | not))) // null) as $t
      | if $t then {pod: $t.metadata.name, node: $t.spec.nodeName}
        else {wait: ([.[].spec.nodeName as $n | $bad[] | select(touches($n)) | .spec.uuid]
          | unique | join(" "))} end'); then
    note "cannot read volumes, retrying"
    pause "$poll"
    continue
  fi
  pod=$(printf '%s' "$decision" | jq -r '.pod // empty')
  if [ -z "$pod" ]; then
    note "waiting for volumes to be healthy: $(printf '%s' "$decision" | jq -r .wait)"
    pause "$poll"
    continue
  fi

  roll "$(printf '%s' "$decision" | jq -r .node)" "$pod" gated
  # Lets the control plane report the restart before the next volume check.
  pause "$settle"
done
