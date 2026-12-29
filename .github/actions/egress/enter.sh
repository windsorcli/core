#!/bin/bash

# Moves the shell that sources this file into the blocked cgroup. egress.sh
# sets it as BASH_ENV, which each bash step reads before its first command.

if ! grep -q ':/windsor-egress$' /proc/self/cgroup; then
  echo "$$" | sudo tee /sys/fs/cgroup/windsor-egress/cgroup.procs > /dev/null || exit 1
fi
