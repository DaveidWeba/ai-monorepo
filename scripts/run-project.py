#!/usr/bin/env python3
"""Run test, lint, build, or check across one, affected, or all registered projects."""

from __future__ import annotations

import argparse
import errno
import json
import shutil
import subprocess
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
REGISTRY_PATH = REPO_ROOT / "projects.json"


def run_cmd(cmd: list[str], cwd: Path) -> None:
    print(f"  $ {' '.join(cmd)}  (in {cwd.relative_to(REPO_ROOT) if cwd != REPO_ROOT else '.'})", flush=True)
    try:
        subprocess.run(cmd, cwd=cwd, check=True)
    except OSError as exc:
        if exc.errno == errno.ENOEXEC:
            resolved = shutil.which(cmd[0]) or cmd[0]
            subprocess.run(["sh", resolved, *cmd[1:]], cwd=cwd, check=True)
        else:
            raise


def run_task_for_project(project: dict, task: str) -> None:
    name = project["name"]
    stack = project["stack"]
    proj_dir = REPO_ROOT / project["path"]

    print(f"==> [{stack}] {name} ({task})", flush=True)

    if stack == "ts":
        if task in ("test", "check"):
            run_cmd(["pnpm", "--filter", f"@repo/{name}", "test"], REPO_ROOT)
        if task in ("lint", "check"):
            run_cmd(["pnpm", "--filter", f"@repo/{name}", "lint"], REPO_ROOT)
            run_cmd(["pnpm", "--filter", f"@repo/{name}", "typecheck"], REPO_ROOT)
        if task == "build":
            run_cmd(["pnpm", "--filter", f"@repo/{name}", "build"], REPO_ROOT)
    elif stack == "py":
        if task in ("test", "check"):
            run_cmd(["uv", "run", "--package", name, "pytest", f"{project['path']}/tests"], REPO_ROOT)
        if task in ("lint", "check"):
            run_cmd(["uv", "run", "ruff", "check", project["path"]], REPO_ROOT)
        if task == "build":
            run_cmd(["uv", "build", "--package", name], REPO_ROOT)
    elif stack == "rust":
        if task in ("test", "check"):
            run_cmd(["cargo", "test", "-p", name], REPO_ROOT)
        if task in ("lint", "check"):
            run_cmd(["cargo", "clippy", "-p", name, "--all-targets", "--", "-D", "warnings"], REPO_ROOT)
        if task == "build":
            run_cmd(["cargo", "build", "-p", name], REPO_ROOT)
    elif stack == "go":
        if task in ("test", "check"):
            run_cmd(["go", "test", "./..."], proj_dir)
        if task in ("lint", "check"):
            run_cmd(["go", "vet", "./..."], proj_dir)
        if task == "build":
            run_cmd(["go", "build", "./..."], proj_dir)
    else:
        raise SystemExit(f"Unsupported stack {stack!r} for project {name!r}")


def main() -> int:
    parser = argparse.ArgumentParser(description="Run tasks across monorepo projects")
    parser.add_argument("task", choices=("test", "lint", "build", "check"))
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--all", action="store_true", help="Run across all registered projects")
    group.add_argument("--project", help="Run for a single project by name")
    group.add_argument("--affected", action="store_true", help="Run only for affected projects")
    parser.add_argument("--base", default="origin/main", help="Base ref for --affected")
    args = parser.parse_args()

    registry = json.loads(REGISTRY_PATH.read_text(encoding="utf-8"))
    projects = registry.get("projects", [])
    by_name = {p["name"]: p for p in projects}

    targets: list[dict] = []
    if args.all:
        targets = projects
    elif args.project:
        if args.project not in by_name:
            raise SystemExit(f"Unknown project: {args.project!r}")
        targets = [by_name[args.project]]
    elif args.affected:
        out = subprocess.check_output(
            [sys.executable, str(REPO_ROOT / "scripts" / "affected.py"), "--base", args.base, "--names-only"],
            cwd=REPO_ROOT,
            text=True,
        )
        names = [line.strip() for line in out.splitlines() if line.strip()]
        targets = [by_name[n] for n in names if n in by_name]

    if not targets:
        print(f"No matching projects to run `{args.task}` on.")
        return 0

    for proj in targets:
        run_task_for_project(proj, args.task)

    print(f"Completed `{args.task}` for {len(targets)} project(s).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
