#!/bin/sh
# Applies the vms ResourceSet, under a test name, with one blank-disk guest that has a boot-key Job.
set -eu

node=$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')
vms=$(printf '[{"name":"bootkey","namespace":"%s","node":"%s","bootKey":true,"runStrategy":"Always","cores":1,"memory":"256Mi","diskSize":"1Gi","diskSource":{},"storageClass":"","cdroms":[],"hostDevices":[],"ports":[],"serviceAnnotations":{},"preference":"","sysprepSecret":"","dedicated":false,"hugepages":""}]' "$NAMESPACE" "$node")
kubectl kustomize ../../../kustomize/virtualization/resources/kubevirt/vms |
  kubevirt_vms="$vms" flux envsubst |
  yq '.metadata.name = "vms-boot-key-test"' |
  kubectl apply -f -
