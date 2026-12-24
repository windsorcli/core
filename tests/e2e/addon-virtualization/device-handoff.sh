#!/bin/sh
# Runs the device-handoff component on one node with a host device selector that matches no hardware.
set -eu

ns=system-virtualization
other=handoff-probe
dir=$(mktemp -d)
node=$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')

cleanup() {
  status=$?
  if [ "$status" -ne 0 ]; then
    kubectl describe daemonset/device-handoff -n "$ns" || true
    kubectl logs daemonset/device-handoff -n "$ns" --tail=40 || true
  fi
  kubectl delete -f "$dir/component.yaml" --ignore-not-found || true
  kubectl label node "$node" virtualization.windsorcli.dev/vfio- || true
  kubectl delete node "$other" --ignore-not-found || true
  rm -rf "$dir"
  exit "$status"
}
trap cleanup EXIT

kubectl kustomize ../../../kustomize/virtualization/resources/kubevirt/device-handoff >"$dir/built.yaml"
kubevirt_pci_host_devices='[{"pciVendorSelector":"ffff:ffff","resourceName":"devices.kubevirt.io/none"}]' \
  flux envsubst <"$dir/built.yaml" >"$dir/component.yaml"
kubectl apply -f "$dir/component.yaml"
kubectl label node "$node" virtualization.windsorcli.dev/vfio=true --overwrite
kubectl rollout status daemonset/device-handoff -n "$ns" --timeout=5m

kubectl create -f - <<EOF
apiVersion: v1
kind: Node
metadata:
  name: $other
EOF
pod=$(kubectl get pod -n "$ns" -l app.kubernetes.io/name=device-handoff -o jsonpath='{.items[0].metadata.name}')
kubectl exec -i -n "$ns" "$pod" -- python3 - "$other" <device-handoff-probe.py

kubectl logs "$pod" -n "$ns" >"$dir/log"
if grep -E "Traceback|sync:" "$dir/log"; then
  echo "The controller logged an error"
  exit 1
fi
restarts=$(kubectl get pod "$pod" -n "$ns" -o jsonpath='{.status.containerStatuses[0].restartCount}')
[ "$restarts" = 0 ] || { echo "The controller restarted $restarts times"; exit 1; }
