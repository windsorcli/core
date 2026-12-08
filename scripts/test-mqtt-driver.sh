#!/usr/bin/env bash
# Unit-tests each MQTT broker driver script via its sibling driver.test.py.
set -euo pipefail

fail=0

while IFS= read -r -d '' test_file; do
  echo "=== $test_file ==="
  if ! python3 -I "$test_file"; then
    fail=1
  fi
done < <(find kustomize/mqtt -name "driver.test.py" -print0)

exit "$fail"
