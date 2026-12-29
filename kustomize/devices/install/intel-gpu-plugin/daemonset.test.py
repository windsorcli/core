"""Checks the rendered intel-gpu-plugin DaemonSet against the vendored one."""
import os
import subprocess
import tempfile

HERE = os.path.realpath(os.path.dirname(__file__))


def yq(document, expression):
    return subprocess.run(
        ["yq", "-r", expression], input=document, capture_output=True, text=True, check=True
    ).stdout.splitlines()


with tempfile.TemporaryDirectory() as tmp:
    tmp = os.path.realpath(tmp)
    with open(os.path.join(tmp, "kustomization.yaml"), "w") as f:
        f.write(f"components:\n  - {os.path.relpath(HERE, tmp)}\n")
    rendered = subprocess.run(
        ["kustomize", "build", tmp], capture_output=True, text=True, check=True
    ).stdout

with open(os.path.join(HERE, "daemonset.yaml")) as f:
    upstream = f.read()

ARGS = '.spec.template.spec.containers[0].args // [] | .[]'
expected = yq(upstream, ARGS) + ["-shared-dev-num=10"]
actual = yq(rendered, ARGS)
assert actual == expected, f"args: {actual}, expected: {expected}"
print("intel-gpu-plugin args: ok")
