#!/usr/bin/env python3
"""Detect directly changed projects and their transitive downstream dependents."""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
from collections import defaultdict, deque
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
REGISTRY_PATH = REPO_ROOT / "projects.json"

ROOT_AFFECTS_ALL = {
    "package.json",
    "pnpm-workspace.yaml",
    "pnpm-lock.yaml",
    "pyproject.toml",
    "uv.lock",
    "Cargo.toml",
    "Cargo.lock",
    "go.work",
    "justfile",
    "projects.json",
}


def git_changed_files(base: str) -> set[str]:
    changed: set[str] = set()

    # Check if base ref exists
    has_base = (
        subprocess.run(
            ["git", "rev-parse", "--verify", "--quiet", base],
            cwd=REPO_ROOT,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        ).returncode
        == 0
    )

    if has_base:
        out = subprocess.check_output(
            ["git", "diff", "--name-only", f"{base}...HEAD"],
            cwd=REPO_ROOT,
            text=True,
        )
        changed.update(line.strip() for line in out.splitlines() if line.strip())

    # Include unstaged, staged, and untracked files
    for cmd in (
        ["git", "diff", "--name-only"],
        ["git", "diff", "--name-only", "--cached"],
        ["git", "ls-files", "--others", "--exclude-standard"],
    ):
        out = subprocess.check_output(cmd, cwd=REPO_ROOT, text=True)
        changed.update(line.strip() for line in out.splitlines() if line.strip())

    return changed


def compute_affected(base: str) -> dict:
    registry = json.loads(REGISTRY_PATH.read_text(encoding="utf-8"))
    projects = registry.get("projects", [])
    by_name = {p["name"]: p for p in projects}

    changed_files = sorted(git_changed_files(base))

    direct: set[str] = set()
    root_changed = False

    for f in changed_files:
        if f in ROOT_AFFECTS_ALL or f.startswith("scripts/"):
            root_changed = True
        for p in projects:
            prefix = p["path"].rstrip("/") + "/"
            if f == p["path"] or f.startswith(prefix):
                direct.add(p["name"])

    # Reverse dependency graph: dep -> list of dependents
    dependents: dict[str, list[str]] = defaultdict(list)
    for p in projects:
        for dep in p.get("depends_on", []):
            dependents[dep].append(p["name"])

    affected: set[str] = set(by_name.keys()) if root_changed else set(direct)
    queue = deque(affected)
    while queue:
        curr = queue.popleft()
        for consumer in dependents.get(curr, []):
            if consumer not in affected:
                affected.add(consumer)
                queue.append(consumer)

    ordered_affected = [p["name"] for p in projects if p["name"] in affected]
    ordered_direct = [p["name"] for p in projects if p["name"] in direct]

    return {
        "base": base,
        "root_changed": root_changed,
        "changed_files": changed_files,
        "direct": ordered_direct,
        "affected": ordered_affected,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Find projects affected by git changes")
    parser.add_argument("--base", default="origin/main", help="Git base ref to diff against")
    parser.add_argument("--json", action="store_true", dest="as_json", help="Emit JSON output")
    parser.add_argument("--names-only", action="store_true", help="Print one affected project name per line")
    args = parser.parse_args()

    result = compute_affected(args.base)

    if args.as_json:
        print(json.dumps(result, indent=2))
        return 0

    if args.names_only:
        for name in result["affected"]:
            print(name)
        return 0

    if not result["changed_files"]:
        print("No changed files detected.")
        return 0

    if result["root_changed"]:
        print("Root workspace or tooling files changed (all projects affected).")
    print(f"Direct projects:   {', '.join(result['direct']) or '(none)'}")
    print(f"Affected projects: {', '.join(result['affected']) or '(none)'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
