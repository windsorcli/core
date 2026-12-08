#!/bin/bash

# Boots a CirrOS VirtualMachine and waits for its login banner on the serial console.

set -euo pipefail

ns=default
name=smoke

# shellcheck disable=SC2329  # called by the EXIT trap
dump() {
  status=$?
  [ "$status" -eq 0 ] && return
  kubectl get vm,vmi,pods -n "$ns" || true
  kubectl get events -n "$ns" --sort-by=.lastTimestamp | tail -n 20 || true
}
trap dump EXIT

kubectl apply -f - <<YAML
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: $name
  namespace: $ns
spec:
  runStrategy: Always
  template:
    spec:
      domain:
        devices:
          disks:
            - name: root
              disk:
                bus: virtio
        resources:
          requests:
            memory: 256Mi
      volumes:
        - name: root
          containerDisk:
            image: quay.io/kubevirt/cirros-container-disk-demo:v1.10.0@sha256:990e5cc9dce936711ef798f8c8009fccb1fb609c36c92a3173bb792ce334d1da
YAML

kubectl wait "vmi/$name" -n "$ns" --for=create --timeout=2m
kubectl wait "vmi/$name" -n "$ns" --for=condition=Ready --timeout=10m
pod=$(kubectl get pod -n "$ns" -l "vm.kubevirt.io/name=$name" -o jsonpath='{.items[0].metadata.name}')

# "kvm" is hardware virtualization and "qemu" is software emulation.
kubectl exec -n "$ns" "$pod" -c compute -- virsh dumpxml "${ns}_${name}" | grep -o "<domain type='[a-z]*'"

for _ in $(seq 60); do
  if kubectl logs "$pod" -n "$ns" -c guest-console-log | grep "login as 'cirros' user" >/dev/null; then
    echo "Guest reached its login banner"
    exit 0
  fi
  sleep 10
done

echo "Guest did not print its login banner within 10m"
kubectl logs "$pod" -n "$ns" -c guest-console-log | tail -n 40
exit 1
