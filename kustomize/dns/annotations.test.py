#!/usr/bin/env python3
"""Check that no manifest sets an annotation prefix that external-dns ignores."""
import pathlib
import sys

PREFIX = "external-dns.alpha.kubernetes.io/"
KUSTOMIZE = pathlib.Path(__file__).resolve().parents[1]

found = [
    f"{path.relative_to(KUSTOMIZE.parent)}:{number}"
    for path in sorted(KUSTOMIZE.rglob("*.yaml"))
    for number, line in enumerate(path.read_text().splitlines(), 1)
    if PREFIX in line
]
if found:
    sys.exit(f"Use the external-dns.kubernetes.io/ prefix, not {PREFIX}:\n" + "\n".join(found))
print("external-dns annotations OK")
