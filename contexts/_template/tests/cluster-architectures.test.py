"""Checks that core exports cluster_architectures, which the CLI reads by name for an air gap bundle.

The blueprint tests see every config block, exported or not, so they cannot check this. Composition
fails when no facet defines an exported block, so this also catches a rename.
"""
import os
import subprocess

BLUEPRINT = os.path.join(os.path.dirname(os.path.realpath(__file__)), "..", "blueprint.yaml")

exports = subprocess.run(
    ["yq", "-r", ".exports[]", BLUEPRINT], capture_output=True, text=True, check=True
).stdout.splitlines()
assert "cluster_architectures" in exports, f"cluster_architectures is not in exports: {exports}"
print("cluster_architectures export: ok")
