#!/bin/sh
# Replaces outdated pods of the OnDelete io-engine DaemonSet one node at a time.
# Skips a node whose restart takes a volume offline, unless the Kubernetes node has the label
# windsorcli.dev/io-engine-restart=allow.
# Exits 0 when no pod is outdated, or when only skipped nodes remain. Otherwise waits, and exits 1
# after run_limit seconds.
set -eu

ns=system-csi
ds=openebs-io-engine
ha_ds=openebs-agent-ha-node
api=/api/v1/namespaces/system-csi/services/openebs-api-rest:8081/proxy/v0
cordon_label=io-engine-roll
drain_label=io-engine-roll-drain
ana_label=openebs.io/csi-node.nvme-ana
allow_label=windsorcli.dev/io-engine-restart
poll=30
drain_timeout=900
settle=60
# Must end before activeDeadlineSeconds of the Job. At that deadline Kubernetes deletes the pod and
# its log, but it keeps a pod that exits by itself.
run_limit=3300

started=$(date +%s)
held=""
last_note=""
skips=""
tmp=$(mktemp -d)

# shellcheck disable=SC2016
jq_defs='
def ready: any(.status.conditions[]?; .type == "Ready" and .status == "True");
def targets($n): .spec.target.node == $n or .state.target.node == $n;
def touches($n): targets($n) or any(.state.replica_topology[]?; .node == $n);
def online_replicas: [.state.replica_topology[]?
  | select(.state == "Online" and (."child-status" // "Online") == "Online")];
def serves($n): targets($n) or any(online_replicas[]; .node == $n);
def healthy: .state.status == "Online" and (online_replicas | length) >= .spec.num_replicas;
def sole_replica($n): online_replicas | length > 0 and all(.[]; .node == $n);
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

# nap sleeps in the background so a TERM from the Job deadline interrupts the wait.
nap() {
  sleep "$1" &
  wait $!
}

# pause sleeps for $1 seconds, then ends the run with its last wait reason if run_limit has passed.
# A subshell cannot end the run, so fetch calls nap instead.
pause() {
  nap "$1"
  [ "$(($(date +%s) - started))" -lt "$run_limit" ] ||
    fail "stopping after $run_limit seconds, the next run continues. Last state: ${last_note:-restarting nodes}"
}

# Bounds each call without --request-timeout, which would add a query parameter to REST calls.
kc() { timeout 45 kubectl "$@"; }

# Runs a kubectl read, retrying transient API errors.
fetch() {
  tries=0
  until fetched=$(kc "$@"); do
    tries=$((tries + 1))
    [ "$tries" -lt 5 ] || return 1
    nap 5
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

# Releases a held storage node and removes the temporary files.
on_exit() {
  if [ -n "$held" ]; then
    release "$held" || log "cannot release storage node $held; the next run retries" >&2
    held=""
  fi
  rm -rf "$tmp"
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

# ha_ready sets ha to true when every HA node agent is Ready on the newest revision, or to false
# when the DaemonSet does not exist. It fails while agents are missing, since a frontend without a
# Ready agent does not switch paths after a drain.
ha_ready() {
  ha_ds_json=$(fetch -n "$ns" get daemonset "$ha_ds" --ignore-not-found -o json) || return 1
  ha=false
  [ -n "$ha_ds_json" ] || return 0
  printf '%s' "$ha_ds_json" | jq -e '(.status.desiredNumberScheduled // 0) as $d
    | .status.observedGeneration == .metadata.generation and $d > 0
      and .status.numberReady == $d and .status.updatedNumberScheduled == $d' >/dev/null || return 1
  ha=true
}

# read_state reads the storage nodes, Kubernetes node labels and volumes for plan. The volumes come
# last, so that retries of the other reads do not age them before a delete.
read_state() {
  rest_get nodes >"$tmp/nodes" &&
    fetch get nodes -o json >"$tmp/k8s-nodes" &&
    rest_get 'volumes?max_entries=0' >"$tmp/volumes"
}

# plan prints a plan for each pod in the JSON list $1, from the last read_state and ha_ready.
# With $2 true the node is already drained, so a target that is still there counts as offline.
plan() {
  printf '%s' "$1" | jq -ce --argjson ha "$ha" --argjson drained "$2" \
    --arg ana "$ana_label" --arg allow "$allow_label" --slurpfile v "$tmp/volumes" \
    --slurpfile s "$tmp/nodes" --slurpfile k "$tmp/k8s-nodes" "$jq_defs"'
    [$k[0].items[] | select(.metadata.labels[$ana] == "false") | .metadata.name] as $no_ana
    | [$k[0].items[] | select(.metadata.labels[$allow] == "allow") | .metadata.name] as $allowed
    | map(.spec.nodeName as $n
      | ready as $ready
      # A drain needs the HA agents, another Online storage node and NVMe ANA on every frontend.
      | ($ha and ($drained | not)
          and any($s[0][]; .id != $n and .state.status == "Online")
          and all($v[0].entries[] | select(targets($n)) | .spec.target.frontend_nodes[]?.name;
            IN($no_ana[]) | not)) as $drain
      | {
          pod: .metadata.name,
          node: $n,
          ready: $ready,
          drain: $drain,
          # Healthy volumes with their only online replica, or a target that may stay, on the node.
          # A drain leaves the target of a one-replica volume next to its replica.
          offline: [$v[0].entries[] | select(healthy)
            | select(sole_replica($n) or (targets($n) and (($drain | not) or .spec.num_replicas < 2)))
            | .spec.uuid],
          # Unhealthy volumes on the node. A pod that is not Ready does not wait for a volume that
          # has no target and no online replica there, since its restart can repair the volume.
          wait: [$v[0].entries[]
            | select((healthy | not) and (if $ready then touches($n) else serves($n) end))
            | .spec.uuid],
          allowed: ($n | IN($allowed[]))
        })'
}

# report_skips logs once per run that the nodes in the plans $1 are skipped, with their volumes.
report_skips() {
  printf '%s' "$1" | jq -r --arg l "$allow_label" '.[]
    | "skipping \(.node): its restart takes volumes offline: \(.offline | join(" ")). "
      + "Stop the workloads that use them, then run: kubectl label node \(.node) \($l)=allow"' >"$tmp/skips"
  while read -r skip; do
    case $skips in
      *"$skip"*) ;;
      *)
        log "$skip"
        skips="$skips$skip;"
        ;;
    esac
  done <"$tmp/skips"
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

# still_safe is true when the restart of the pod in the plan $1 is still safe on a new read of the
# cluster.
still_safe() {
  ha_ready && read_state || return 1
  recheck=$(plan "$(printf '%s' "$1" |
    jq -c '[{metadata: {name: .pod}, spec: {nodeName: .node},
      status: {conditions: [{type: "Ready", status: (if .ready then "True" else "False" end)}]}}]')" \
    true) || return 1
  printf '%s' "$recheck" | jq -e '.[0] | .wait == [] and (.allowed or .offline == [])' >/dev/null
}

# roll replaces the pod in the plan $1. It cordons the storage node first, and drains it if the plan
# says so. With $2 set to "stopped", the storage node is not Online and the pod is replaced at once.
# Returns 1 with the pod in place when the volumes changed before the delete.
roll() {
  last_note=""
  pod=$(printf '%s' "$1" | jq -r .pod)
  node=$(printf '%s' "$1" | jq -r .node)
  if [ "$2" != stopped ]; then
    held=$node
    rest_put "nodes/$node/cordon/$cordon_label" || fail "cannot cordon storage node $node"
    if printf '%s' "$1" | jq -e .drain >/dev/null; then
      log "draining storage node $node"
      drain "$node" || fail "storage node $node did not drain within $drain_timeout seconds"
    else
      log "storage node $node restarts without a drain"
    fi
    if ! still_safe "$1"; then
      log "the state changed before the restart of $node, so $pod stays"
      release "$node" || fail "cannot release storage node $node"
      held=""
      return 1
    fi
  fi
  log "deleting $pod on $node for revision $hash"
  kc -n "$ns" delete pod "$pod" --ignore-not-found --wait=false ||
    fail "cannot delete $pod"
  until pod_updated "$node"; do
    note "waiting for a Ready $ds pod of revision $hash on $node"
    pause 10
  done
  until node_online "$node"; do
    note "waiting for storage node $node to be Online"
    pause 10
  done
  if [ -n "$held" ]; then
    release "$node" || fail "cannot release storage node $node"
    held=""
  fi
  log "$node runs revision $hash"
  last_note=""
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

  # The DaemonSet controller has not placed this pod on a node, so it runs nothing.
  pod=$(printf '%s' "$outdated" | jq -r 'first(.[] | select(.spec.nodeName | not) | .metadata.name) // empty')
  if [ -n "$pod" ]; then
    kc -n "$ns" delete pod "$pod" --ignore-not-found --wait=false || fail "cannot delete $pod"
    pause "$poll"
    continue
  fi

  if ! read_state; then
    note "cannot read the volumes and nodes, retrying"
    pause "$poll"
    continue
  fi

  # A pod that is not Ready on a storage node that is not Online goes first, since the restart
  # takes nothing more offline.
  stopped=$(printf '%s' "$outdated" | jq -c --slurpfile s "$tmp/nodes" "$jq_defs"'
    [$s[0][] | select(.state.status == "Online") | .id] as $online
    | first(.[] | select((ready | not) and (.spec.nodeName | IN($online[]) | not))
      | {pod: .metadata.name, node: .spec.nodeName}) // empty') || fail "cannot read storage nodes"
  if [ -n "$stopped" ]; then
    log "$(printf '%s' "$stopped" | jq -r '"\(.pod) is not Ready and storage node \(.node) is not Online"')"
    roll "$stopped" stopped
    pause "$settle"
    continue
  fi

  if ! ha_ready; then
    note "waiting for every $ha_ds pod to be Ready"
    pause "$poll"
    continue
  fi

  # While a pod is not Ready, only a pod that is not Ready can be replaced.
  others=$(printf '%s' "$pods" | jq -er --argjson d "$desired" "$jq_defs"'
    [.items[] | select(ready | not) | .metadata.name] as $unready
    | if (.items | length) < $d then "\($d - (.items | length)) missing"
      else $unready | join(" ") end') || fail "cannot read $ds pods"
  candidates=$(printf '%s' "$outdated" | jq -c --arg o "$others" "$jq_defs"'
    map(select($o == "" or (ready | not)))')
  plans=$(plan "$candidates" false) || fail "cannot read the volumes of the outdated pods"
  skipped=$(printf '%s' "$plans" | jq -c 'map(select(.offline != [] and (.allowed | not)))')
  report_skips "$skipped"
  next=$(printf '%s' "$plans" | jq -c '
    first(.[] | select(.wait == [] and (.allowed or .offline == []))) // empty')
  if [ -n "$next" ]; then
    if roll "$next" gated; then
      # Lets the control plane report the restart before the next volume check.
      pause "$settle"
    else
      pause "$poll"
    fi
    continue
  fi
  if [ -n "$others" ]; then
    note "waiting for $ds pods to be Ready: $others"
    pause "$poll"
    continue
  fi
  waiting=$(printf '%s' "$plans" | jq -r '
    [.[] | select(.allowed or .offline == []) | .wait[]] | unique | join(" ")')
  if [ -n "$waiting" ]; then
    note "waiting for volumes to be healthy: $waiting"
    pause "$poll"
    continue
  fi
  log "only skipped nodes still run an old $ds revision: $(printf '%s' "$skipped" | jq -r 'map(.node) | join(" ")')"
  exit 0
done
