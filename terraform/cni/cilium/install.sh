#!/bin/sh
# Installs the Cilium chart once and waits for the rollout. Flux owns the release after that.
set -eu

# Prints the seconds until $deadline, at least 1.
left() {
  seconds=$((deadline - $(date +%s)))
  [ "$seconds" -gt 0 ] || seconds=1
  echo "${seconds}s"
}

# Waits up to $1 seconds in total for every Cilium workload.
# One operator is enough, because two replicas cannot share a node.
rollout() {
  deadline=$(($(date +%s) + $1))
  for workload in daemonset/cilium daemonset/cilium-envoy; do
    kubectl rollout status "$workload" --namespace kube-system --timeout="$(left)" || return 1
  done
  kubectl wait deployment/cilium-operator --for=condition=Available --namespace kube-system --timeout="$(left)"
}

# Downloads the chart to /tmp/chart, in up to 5 attempts.
pull() {
  attempt=1
  until helm pull "$@" --version "$CHART_VERSION" --destination /tmp/chart; do
    [ "$attempt" -lt 5 ] || return 1
    attempt=$((attempt + 1))
    sleep 5
  done
}

crd=$(kubectl get crd helmreleases.helm.toolkit.fluxcd.io --ignore-not-found --output name)
if [ -n "$crd" ]; then
  owner=$(kubectl get helmreleases.helm.toolkit.fluxcd.io cilium --namespace system-cni --ignore-not-found --output name)
  if [ -n "$owner" ]; then
    echo "HelmRelease system-cni/cilium owns Cilium. Nothing to install."
    exit 0
  fi
fi

releases=$(helm list --namespace kube-system --filter '^cilium$' --output json)
status=$(echo "$releases" | jq -r '.[0].status // "none"')
echo "Helm release kube-system/cilium: $status"

# The chart permits unavailable agents, so the deployed status does not show a working Cilium.
if [ "$status" = deployed ] && rollout 10; then
  echo "Cilium works. Nothing to install."
  exit 0
fi

# --ca-file trusts only the file it names, so the file also gets the public roots.
if [ -s /config/ca.crt ]; then
  cat /etc/ssl/certs/ca-certificates.crt /config/ca.crt > /tmp/ca.crt
fi

mkdir -p /tmp/chart
# CHART_ARGS holds several arguments.
# shellcheck disable=SC2086
pull $CHART_ARGS

# Helm refuses to upgrade a release in one of these states.
case "$status" in
  pending-install | uninstalling) helm uninstall cilium --namespace kube-system --wait ;;
  pending-*) helm rollback cilium --namespace kube-system ;;
esac

# --take-ownership adopts objects without Helm labels, such as the cilium-ca Secret that certgen creates.
# Client-side apply lets Flux remove a field that this install sets.
helm upgrade cilium /tmp/chart/cilium-*.tgz --install --namespace kube-system \
  --values /config/values.yaml --take-ownership --server-side=false

if ! rollout 600; then
  kubectl get pods --namespace kube-system --selector app.kubernetes.io/part-of=cilium --output wide
  echo "Cilium did not become ready."
  exit 1
fi
echo "Cilium is installed."
