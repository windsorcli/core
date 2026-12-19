#!/usr/bin/env python3
"""Fail when a change adds a bare ${var} substitution to a top-level directory."""
import argparse
import os
import re
import subprocess
import sys

SUBST = re.compile(r"(?<!\$)\$\{([A-Za-z_][A-Za-z0-9_]*)([^}]*)\}")
DEFAULT_OPS = (":-", ":=", "-", "=")


def git(*args):
    return subprocess.run(["git", *args], check=True, capture_output=True).stdout


def bare_vars(text):
    found = set()
    for name, rest in SUBST.findall(text):
        if not rest.startswith(DEFAULT_OPS):
            found.add(name)
    return found


def files_at(rev, root):
    return git("ls-tree", "-r", "--name-only", rev, "--", root).decode().splitlines()


def read_at(rev, path):
    try:
        return git("show", f"{rev}:{path}").decode()
    except (subprocess.CalledProcessError, UnicodeDecodeError):
        return ""


def read_head(path):
    try:
        with open(path, encoding="utf-8") as f:
            return f.read()
    except (OSError, UnicodeDecodeError):
        return ""


def by_directory(root, paths, reader):
    result = {}
    for path in paths:
        parts = os.path.relpath(path, root).split(os.sep)
        if len(parts) < 2:
            continue
        result.setdefault(parts[0], set()).update(bare_vars(reader(path)))
    return result


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--base", required=True, help="git ref of the pull request base")
    parser.add_argument("--path", default="kustomize", help="directory whose children are checked")
    args = parser.parse_args()

    root = args.path.rstrip("/")
    base = git("merge-base", args.base, "HEAD").decode().strip()
    head_paths = git("ls-files", "--", root).decode().splitlines()
    head = by_directory(root, head_paths, read_head)
    before = by_directory(root, files_at(base, root), lambda p: read_at(base, p))

    failed = False
    for directory in sorted(head):
        for name in sorted(head[directory] - before.get(directory, set())):
            failed = True
            print(
                f"::error title=Substitution without a default::"
                f"${{{name}}} in {root}/{directory} has no default. "
                f"Use ${{{name}:-value}}, ${{{name}:=value}}, or ${{{name}:-}}."
            )
    if failed:
        return 1
    print(f"No new bare substitutions under {root}/ since {base[:12]}.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
