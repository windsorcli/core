#!/usr/bin/env bash
# Runs the tests of the KubeVirt device handoff controller.
set -euo pipefail

python3 -I kustomize/virtualization/resources/kubevirt/device-handoff/handoff.test.py
