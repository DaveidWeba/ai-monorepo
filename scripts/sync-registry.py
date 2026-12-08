#!/usr/bin/env python3
"""Validate projects.json and keep PROJECTS.md in sync."""

from __future__ import annotations

import argparse
import json
import re
import sys
import tomllib
from collections import defaultdict
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
REGISTRY_PATH = REPO_ROOT / "projects.json"
PROJECTS_MD_PATH = REPO_ROOT / "PROJECTS.md"

VALID_CATEGORIES = ("apps", "packages", "tools", "automation")
VALID_PLATFORMS = ("macos", "windows", "linux", "cross-platform")
VALID_STACKS = ("ts", "py", "rust", "go", "sh", "ps1")
NAME_RE = re.compile(r"^[a-z][a-z0-9-]*$")
AUTOMATION_PATH_RE = re.compile(
    r"^automation/(macos|windows|linux|cross-platform)/[a-z][a-z0-9-]*$"
)


def load_registry() -> dict:
    if not REGISTRY_PATH.exists():
        raise SystemExit(f"Missing registry file: {REGISTRY_PATH}")
    return json.loads(REGISTRY_PATH.read_text(encoding="utf-8"))


def parse_go_work_uses() -> set[str]:
    go_work = REPO_ROOT / "go.work"
    if not go_work.exists():
        return set()
    content = go_work.read_text(encoding="utf-8")
    uses: set[str] = set()
    in_block = False
    for raw_line in content.splitlines():
        line = raw_line.split("//", 1)[0].strip()
        if not line:
            continue
        if line.startswith("use ("):
            in_block = True
            continue
        if in_block:
            if line == ")":
                in_block = False
                continue
            uses.add(line.strip('"').lstrip("./"))
        elif line.startswith("use "):
            uses.add(line[4:].strip().strip('"').lstrip("./"))
    return uses


def validate_registry(data: dict) -> list[str]:
    errors: list[str] = []
    if data.get("version") != 1:
        errors.append(f"Unsupported projects.json version: {data.get('version')!r}")

    projects = data.get("projects")
    if not isinstance(projects, list):
        return ["projects.json must contain a 'projects' list"]

    seen_names: set[str] = set()
    seen_paths: set[str] = set()
    by_name: dict[str, dict] = {}

    cargo_members = set(
        tomllib.loads((REPO_ROOT / "Cargo.toml").read_text(encoding="utf-8"))
        .get("workspace", {})
        .get("members", [])
    )
    uv_members = set(
        tomllib.loads((REPO_ROOT / "pyproject.toml").read_text(encoding="utf-8"))
        .get("tool", {})
        .get("uv", {})
        .get("workspace", {})
        .get("members", [])
    )
    go_uses = parse_go_work_uses()

    for idx, proj in enumerate(projects):
        if not isinstance(proj, dict):
            errors.append(f"projects[{idx}] must be an object")
            continue

        name = proj.get("name", "")
        path = proj.get("path", "")
        category = proj.get("category", "")
        platform = proj.get("platform")
        stack = proj.get("stack", "")
        desc = proj.get("description", "")
        depends_on = proj.get("depends_on", [])

        if not isinstance(name, str) or not NAME_RE.match(name):
            errors.append(f"Invalid project name: {name!r}")
        if name in seen_names:
            errors.append(f"Duplicate project name: {name!r}")
        seen_names.add(name)

        if category not in VALID_CATEGORIES:
            errors.append(f"Project {name!r} has invalid category: {category!r}")
        if stack not in VALID_STACKS:
            errors.append(f"Project {name!r} has invalid stack: {stack!r}")
        if not isinstance(desc, str) or not desc.strip():
            errors.append(f"Project {name!r} must have a non-empty description")

        if category == "automation":
            if platform not in VALID_PLATFORMS:
                errors.append(
                    f"Automation project {name!r} must declare platform in {VALID_PLATFORMS}: {platform!r}"
                )
            elif not isinstance(path, str) or not AUTOMATION_PATH_RE.match(path):
                errors.append(
                    f"Automation project {name!r} path {path!r} must match automation/{platform}/<slug>"
                )
            elif not path.startswith(f"automation/{platform}/"):
                errors.append(
                    f"Automation project {name!r} path {path!r} must match platform {platform!r}"
                )
        else:
            if platform is not None:
                errors.append(f"Non-automation project {name!r} must not set 'platform'")
            expected_path = f"{category}/{name}"
            if path != expected_path:
                errors.append(f"Project {name!r} path {path!r} must match {expected_path!r}")

        if path in seen_paths:
            errors.append(f"Duplicate project path: {path!r}")
        seen_paths.add(path)

        proj_dir = REPO_ROOT / path
        if not proj_dir.is_dir():
            errors.append(f"Project directory does not exist: {path}")
        elif not (proj_dir / "AGENTS.md").is_file():
            errors.append(f"Project {name!r} is missing {path}/AGENTS.md")

        if stack == "rust" and path not in cargo_members:
            errors.append(f"Rust project {name!r} ({path}) is missing from root Cargo.toml workspace.members")
        if stack == "py" and path not in uv_members:
            errors.append(f"Python project {name!r} ({path}) is missing from root pyproject.toml tool.uv.workspace.members")
        if stack == "go" and path not in go_uses:
            errors.append(f"Go project {name!r} ({path}) is missing from root go.work")
        if stack == "ts" and proj_dir.is_dir() and not (proj_dir / "package.json").is_file():
            errors.append(f"TypeScript project {name!r} ({path}) is missing package.json")

        if not isinstance(depends_on, list) or not all(isinstance(d, str) for d in depends_on):
            errors.append(f"Project {name!r} depends_on must be a list of strings")

        by_name[name] = proj

    # Validate dependency references and check for cycles
    graph: dict[str, list[str]] = defaultdict(list)
    for name, proj in by_name.items():
        for dep in proj.get("depends_on", []):
            if dep == name:
                errors.append(f"Project {name!r} cannot depend on itself")
            elif dep not in by_name:
                errors.append(f"Project {name!r} depends on unknown project {dep!r}")
            else:
                graph[name].append(dep)

    visiting: set[str] = set()
    visited: set[str] = set()

    def dfs(node: str, trail: list[str]) -> None:
        if node in visiting:
            cycle = " -> ".join(trail[trail.index(node) :] + [node])
            errors.append(f"Dependency cycle detected: {cycle}")
            return
        if node in visited:
            return
        visiting.add(node)
        for dep in graph.get(node, []):
            dfs(dep, trail + [dep])
        visiting.remove(node)
        visited.add(node)

    for node in sorted(by_name):
        if node not in visited:
            dfs(node, [node])

    return errors


def render_projects_md(data: dict) -> str:
    projects: list[dict] = sorted(
        data.get("projects", []),
        key=lambda p: (
            VALID_CATEGORIES.index(p["category"]),
            p.get("platform", ""),
            p["name"],
        ),
    )

    lines: list[str] = [
        "# Projects",
        "",
        "<!-- Generated by `python3 scripts/sync-registry.py` from `projects.json`. Do not edit manually. -->",
        "",
        "This index tracks every project in `ai-monorepo`, its stack, target platform (for automation projects), local agent guide, and cross-project dependencies.",
        "",
        "To add a new project, run:",
        "",
        "```bash",
        'just new <apps|packages|tools|automation/macos|automation/windows|automation/linux|automation/cross-platform> <name> <ts|py|rust|go|sh|ps1> "Short description"',
        "```",
        "",
    ]

    if not projects:
        lines.extend(
            [
                "## Registry",
                "",
                "_No projects registered yet._ Run `just new` to scaffold the first project.",
                "",
            ]
        )
        return "\n".join(lines)

    counts_by_stack = defaultdict(int)
    for p in projects:
        counts_by_stack[p["stack"]] += 1
    summary_parts = [f"**{len(projects)}** total"] + [
        f"{stack}: {counts_by_stack[stack]}" for stack in VALID_STACKS if counts_by_stack[stack]
    ]
    lines.extend(
        [
            "## Registry",
            "",
            " | ".join(summary_parts),
            "",
            "| Project | Category | Platform | Stack | Depends On | Guide | Description |",
            "| --- | --- | --- | --- | --- | --- | --- |",
        ]
    )

    for p in projects:
        deps = ", ".join(f"`{d}`" for d in p.get("depends_on", [])) or "—"
        platform_cell = f"`{p['platform']}`" if p.get("platform") else "—"
        guide = f"[AGENTS.md]({p['path']}/AGENTS.md)"
        proj_link = f"[`{p['name']}`]({p['path']})"
        lines.append(
            f"| {proj_link} | `{p['category']}` | {platform_cell} | `{p['stack']}` | {deps} | {guide} | {p['description']} |"
        )

    edges = [
        (p["name"], dep)
        for p in projects
        for dep in p.get("depends_on", [])
    ]
    if edges:
        lines.extend(["", "## Dependency Graph", "", "```mermaid", "flowchart LR"])
        for p in projects:
            node_id = p["name"].replace("-", "_")
            lines.append(f'    {node_id}["{p["name"]} ({p["stack"]})"]')
        for src, dst in edges:
            lines.append(f"    {src.replace('-', '_')} --> {dst.replace('-', '_')}")
        lines.extend(["```", ""])
    else:
        lines.append("")

    return "\n".join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description="Validate projects.json and sync PROJECTS.md")
    parser.add_argument(
        "--check",
        action="store_true",
        help="Validate registry and verify PROJECTS.md is up to date without modifying files",
    )
    args = parser.parse_args()

    data = load_registry()
    errors = validate_registry(data)
    if errors:
        print("Registry validation failed:", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1

    rendered = render_projects_md(data)
    if args.check:
        if not PROJECTS_MD_PATH.exists():
            print("PROJECTS.md is missing. Run `just sync-registry`.", file=sys.stderr)
            return 1
        current = PROJECTS_MD_PATH.read_text(encoding="utf-8")
        if current != rendered:
            print("PROJECTS.md is out of date with projects.json. Run `just sync-registry`.", file=sys.stderr)
            return 1
        print(f"Registry valid ({len(data['projects'])} projects); PROJECTS.md is in sync.")
        return 0

    PROJECTS_MD_PATH.write_text(rendered, encoding="utf-8")
    print(f"Synced PROJECTS.md ({len(data['projects'])} projects).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
