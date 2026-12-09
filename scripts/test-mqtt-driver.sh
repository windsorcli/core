#!/usr/bin/env bash
# Runs each MQTT broker *.test.py; broker.test.py needs Docker.
set -euo pipefail

fail=0

while IFS= read -r -d '' test_file; do
  echo "=== $test_file ==="
  if ! python3 -I "$test_file"; then
    fail=1
  fi
done < <(find kustomize/mqtt -name "*.test.py" -print0)

exit "$fail"
