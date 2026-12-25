#!/usr/bin/env bash
# Runs the tests of the KubeVirt VM boot-key Job script.
set -euo pipefail

python3 -I kustomize/virtualization/resources/kubevirt/vms/boot-key.test.py
