#!/bin/bash

# Moves the shell that sources this file into the blocked cgroup. egress.sh
# sets it as BASH_ENV, which each bash step reads before its first command.
# EGRESS_BASH_ENV has the BASH_ENV that the job set before the block.

if ! grep -q ':/windsor-egress$' /proc/self/cgroup; then
  echo "$$" | sudo tee /sys/fs/cgroup/windsor-egress/cgroup.procs > /dev/null || exit 1
fi

if [ -n "${EGRESS_BASH_ENV:-}" ]; then
  # shellcheck source=/dev/null
  . "$EGRESS_BASH_ENV"
fi
