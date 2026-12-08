#!/usr/bin/env python3
"""Scaffold a new project and register it in the monorepo workspaces and projects.json."""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
import tomllib
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
TEMPLATES_DIR = REPO_ROOT / "templates"
REGISTRY_PATH = REPO_ROOT / "projects.json"

VALID_CATEGORIES = ("apps", "packages", "tools", "automation")
VALID_PLATFORMS = ("macos", "windows", "linux", "cross-platform")
VALID_TARGETS = (
    "apps",
    "packages",
    "tools",
    "automation/macos",
    "automation/windows",
    "automation/linux",
    "automation/cross-platform",
)
VALID_STACKS = ("ts", "py", "rust", "go", "sh", "ps1")
NAME_RE = re.compile(r"^[a-z][a-z0-9-]*$")


def render_template(src: Path, dest: Path, replacements: dict[str, str], *, executable: bool = False) -> None:
    content = src.read_text(encoding="utf-8")
    for key, value in replacements.items():
        content = content.replace(f"{{{{{key}}}}}", value)
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_text(content, encoding="utf-8")
    if executable:
        dest.chmod(0o755)


def add_toml_member(toml_path: Path, section_header: str, member_path: str) -> None:
    """Idempotently append a member path to a TOML `members = [...]` array."""
    text = toml_path.read_text(encoding="utf-8")
    parsed = tomllib.loads(text)

    if section_header == "[workspace]":
        existing = list(parsed.get("workspace", {}).get("members", []))
    else:
        existing = list(parsed.get("tool", {}).get("uv", {}).get("workspace", {}).get("members", []))

    if member_path in existing:
        return

    updated = sorted(existing + [member_path])
    formatted_items = ",\n".join(f'    "{m}"' for m in updated)
    replacement = f"members = [\n{formatted_items},\n]"

    section_idx = text.find(section_header)
    if section_idx == -1:
        raise SystemExit(f"Could not locate {section_header} in {toml_path}")

    next_section = re.search(r"\n\[", text[section_idx + len(section_header) :])
    section_end = section_idx + len(section_header) + next_section.start() if next_section else len(text)
    section_body = text[section_idx:section_end]

    new_body, count = re.subn(
        r"members\s*=\s*\[[^\]]*\]",
        replacement,
        section_body,
        count=1,
        flags=re.DOTALL,
    )
    if count != 1:
        raise SystemExit(f"Could not locate `members = [...]` under {section_header} in {toml_path}")

    toml_path.write_text(text[:section_idx] + new_body + text[section_end:], encoding="utf-8")


def scaffold_ts(proj_dir: Path, replacements: dict[str, str]) -> dict[str, str]:
    tpl = TEMPLATES_DIR / "ts"
    render_template(tpl / "package.json", proj_dir / "package.json", replacements)
    render_template(tpl / "tsconfig.json", proj_dir / "tsconfig.json", replacements)
    render_template(tpl / "src" / "index.ts", proj_dir / "src" / "index.ts", replacements)
    render_template(tpl / "test" / "index.test.ts", proj_dir / "test" / "index.test.ts", replacements)
    return {
        "ENTRYPOINT": "src/index.ts",
        "TESTS_PATH": "test/index.test.ts",
        "TEST_CMD": f"pnpm --filter @repo/{replacements['PROJECT_NAME']} test",
        "LINT_CMD": f"pnpm --filter @repo/{replacements['PROJECT_NAME']} lint",
        "BUILD_CMD": f"pnpm --filter @repo/{replacements['PROJECT_NAME']} build",
    }


def scaffold_py(proj_dir: Path, replacements: dict[str, str]) -> dict[str, str]:
    tpl = TEMPLATES_DIR / "py"
    pkg = replacements["PACKAGE_NAME"]
    render_template(tpl / "pyproject.toml", proj_dir / "pyproject.toml", replacements)
    render_template(tpl / "init.py", proj_dir / "src" / pkg / "__init__.py", replacements)
    render_template(tpl / "test_smoke.py", proj_dir / "tests" / "test_smoke.py", replacements)
    add_toml_member(REPO_ROOT / "pyproject.toml", "[tool.uv.workspace]", replacements["PROJECT_PATH"])
    return {
        "ENTRYPOINT": f"src/{pkg}/__init__.py",
        "TESTS_PATH": "tests/",
        "TEST_CMD": f"uv run --package {replacements['PROJECT_NAME']} pytest {replacements['PROJECT_PATH']}/tests",
        "LINT_CMD": f"uv run ruff check {replacements['PROJECT_PATH']}",
        "BUILD_CMD": f"uv build --package {replacements['PROJECT_NAME']}",
    }


def scaffold_rust(proj_dir: Path, category: str, replacements: dict[str, str]) -> dict[str, str]:
    tpl = TEMPLATES_DIR / "rust"
    render_template(tpl / "Cargo.toml", proj_dir / "Cargo.toml", replacements)
    render_template(tpl / "lib.rs", proj_dir / "src" / "lib.rs", replacements)
    entrypoint = "src/lib.rs"
    if category in ("apps", "tools", "automation"):
        render_template(tpl / "main.rs", proj_dir / "src" / "main.rs", replacements)
        entrypoint = "src/main.rs (binary) & src/lib.rs (library)"
    add_toml_member(REPO_ROOT / "Cargo.toml", "[workspace]", replacements["PROJECT_PATH"])
    return {
        "ENTRYPOINT": entrypoint,
        "TESTS_PATH": "src/lib.rs (#[cfg(test)])",
        "TEST_CMD": f"cargo test -p {replacements['PROJECT_NAME']}",
        "LINT_CMD": f"cargo clippy -p {replacements['PROJECT_NAME']} --all-targets",
        "BUILD_CMD": f"cargo build -p {replacements['PROJECT_NAME']}",
    }


def scaffold_go(proj_dir: Path, category: str, replacements: dict[str, str]) -> dict[str, str]:
    tpl = TEMPLATES_DIR / "go"
    is_main = category in ("apps", "tools", "automation")
    go_pkg = "main" if is_main else replacements["PACKAGE_NAME"].replace("_", "")
    go_replacements = {**replacements, "GO_PACKAGE": go_pkg}

    render_template(tpl / "go.mod", proj_dir / "go.mod", go_replacements)
    if is_main:
        render_template(tpl / "main.go", proj_dir / "main.go", go_replacements)
        entrypoint = "main.go"
    else:
        render_template(tpl / "lib.go", proj_dir / f"{go_pkg}.go", go_replacements)
        entrypoint = f"{go_pkg}.go"
    render_template(tpl / "smoke_test.go", proj_dir / "smoke_test.go", go_replacements)

    subprocess.run(
        ["go", "work", "use", f"./{replacements['PROJECT_PATH']}"],
        cwd=REPO_ROOT,
        check=True,
    )
    return {
        "ENTRYPOINT": entrypoint,
        "TESTS_PATH": "smoke_test.go",
        "TEST_CMD": f"(cd {replacements['PROJECT_PATH']} && go test ./...)",
        "LINT_CMD": f"(cd {replacements['PROJECT_PATH']} && go vet ./...)",
        "BUILD_CMD": f"(cd {replacements['PROJECT_PATH']} && go build ./...)",
    }


def scaffold_sh(proj_dir: Path, replacements: dict[str, str]) -> dict[str, str]:
    tpl = TEMPLATES_DIR / "sh"
    render_template(tpl / "src" / "main.sh", proj_dir / "src" / "main.sh", replacements, executable=True)
    render_template(
        tpl / "tests" / "test_smoke.sh",
        proj_dir / "tests" / "test_smoke.sh",
        replacements,
        executable=True,
    )
    render_template(tpl / "gitignore", proj_dir / ".gitignore", replacements)
    return {
        "ENTRYPOINT": "src/main.sh",
        "TESTS_PATH": "tests/test_smoke.sh",
        "TEST_CMD": f"just project-test {replacements['PROJECT_NAME']}",
        "LINT_CMD": f"just project-lint {replacements['PROJECT_NAME']}",
        "BUILD_CMD": f"just project-build {replacements['PROJECT_NAME']}",
    }


def scaffold_ps1(proj_dir: Path, replacements: dict[str, str]) -> dict[str, str]:
    tpl = TEMPLATES_DIR / "ps1"
    render_template(tpl / "src" / "main.ps1", proj_dir / "src" / "main.ps1", replacements)
    render_template(tpl / "tests" / "Smoke.Tests.ps1", proj_dir / "tests" / "Smoke.Tests.ps1", replacements)
    render_template(tpl / "gitignore", proj_dir / ".gitignore", replacements)
    return {
        "ENTRYPOINT": "src/main.ps1",
        "TESTS_PATH": "tests/Smoke.Tests.ps1",
        "TEST_CMD": f"just project-test {replacements['PROJECT_NAME']}",
        "LINT_CMD": f"just project-lint {replacements['PROJECT_NAME']}",
        "BUILD_CMD": f"just project-build {replacements['PROJECT_NAME']}",
    }


def parse_target(raw_target: str, slug: str) -> tuple[str, str | None, str, str]:
    """Return `(category, platform, project_name, rel_path)`."""
    if raw_target.startswith("automation/"):
        _, platform = raw_target.split("/", 1)
        if platform not in VALID_PLATFORMS:
            raise SystemExit(f"Unsupported automation platform {platform!r}; expected one of {VALID_PLATFORMS}")
        prefix = f"{platform}-"
        project_name = slug if slug.startswith(prefix) else f"{prefix}{slug}"
        rel_path = f"automation/{platform}/{slug}"
        return "automation", platform, project_name, rel_path
    return raw_target, None, slug, f"{raw_target}/{slug}"


def main() -> int:
    parser = argparse.ArgumentParser(description="Scaffold and register a new monorepo project")
    parser.add_argument("category", choices=VALID_TARGETS)
    parser.add_argument("name", help="Kebab-case project slug (e.g. hello-api or system-maintenance)")
    parser.add_argument("stack", choices=VALID_STACKS)
    parser.add_argument(
        "description",
        nargs="?",
        default="",
        help="Short one-line description of the project",
    )
    args = parser.parse_args()

    if not NAME_RE.match(args.name):
        raise SystemExit(
            f"Invalid project name {args.name!r}: must be lowercase kebab-case matching ^[a-z][a-z0-9-]*$"
        )

    category, platform, project_name, rel_path = parse_target(args.category, args.name)
    proj_dir = REPO_ROOT / rel_path
    if proj_dir.exists():
        raise SystemExit(f"Directory already exists: {rel_path}")

    registry = json.loads(REGISTRY_PATH.read_text(encoding="utf-8"))
    if any(p["name"] == project_name for p in registry["projects"]):
        raise SystemExit(f"Project {project_name!r} is already registered in projects.json")

    description = args.description.strip() or f"{project_name} ({args.stack} project)"
    package_name = project_name.replace("-", "_")

    replacements = {
        "PROJECT_NAME": project_name,
        "PACKAGE_NAME": package_name,
        "PROJECT_PATH": rel_path,
        "PROJECT_CATEGORY": category,
        "PROJECT_PLATFORM": platform or "none",
        "PROJECT_STACK": args.stack,
        "PROJECT_DESCRIPTION": description,
    }

    if args.stack == "ts":
        meta = scaffold_ts(proj_dir, replacements)
    elif args.stack == "py":
        meta = scaffold_py(proj_dir, replacements)
    elif args.stack == "rust":
        meta = scaffold_rust(proj_dir, category, replacements)
    elif args.stack == "go":
        meta = scaffold_go(proj_dir, category, replacements)
    elif args.stack == "sh":
        meta = scaffold_sh(proj_dir, replacements)
    elif args.stack == "ps1":
        meta = scaffold_ps1(proj_dir, replacements)
    else:
        raise SystemExit(f"Unsupported stack: {args.stack}")

    render_template(
        TEMPLATES_DIR / "AGENTS.project.md",
        proj_dir / "AGENTS.md",
        {**replacements, **meta},
    )

    entry: dict = {
        "name": project_name,
        "path": rel_path,
        "category": category,
    }
    if platform is not None:
        entry["platform"] = platform
    entry.update(
        {
            "stack": args.stack,
            "description": description,
            "depends_on": [],
        }
    )
    if platform is not None:
        entry["tags"] = [platform, "rmm"]

    registry["projects"].append(entry)
    registry["projects"].sort(
        key=lambda p: (
            VALID_CATEGORIES.index(p["category"]),
            p.get("platform", ""),
            p["name"],
        )
    )
    REGISTRY_PATH.write_text(json.dumps(registry, indent=2) + "\n", encoding="utf-8")

    subprocess.run(
        [sys.executable, str(REPO_ROOT / "scripts" / "sync-registry.py")],
        cwd=REPO_ROOT,
        check=True,
    )

    print(f"Created {rel_path} (name={project_name}, stack={args.stack}) and updated workspace + registry.")
    print(f"Next: run `just setup` (if dependencies need syncing) and `just project-check {project_name}`.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
