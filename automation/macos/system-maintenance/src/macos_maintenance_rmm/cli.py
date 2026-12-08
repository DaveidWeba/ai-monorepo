"""CLI entrypoints for building and linting `automation/macos/system-maintenance`."""

from __future__ import annotations

import argparse
import sys
from collections.abc import Sequence
from pathlib import Path

from macos_maintenance_rmm.bash32_lint import LintError, lint_all, lint_file
from macos_maintenance_rmm.bundler import BundleError, build_bundle

__all__ = [
    "build_main",
    "lint_main",
    "resolve_project_dir",
]


def resolve_project_dir(project_dir: str | Path | None = None) -> Path:
    """Locate the `automation/macos/system-maintenance` project directory."""
    if project_dir is not None:
        return Path(project_dir).resolve()

    cwd = Path.cwd().resolve()
    if (cwd / "src" / "shell").is_dir() or (cwd / "src" / "macos_maintenance_rmm").is_dir():
        return cwd

    monorepo_sub = cwd / "automation" / "macos" / "system-maintenance"
    if monorepo_sub.is_dir():
        return monorepo_sub

    package_root = Path(__file__).resolve().parents[2]
    if (package_root / "pyproject.toml").is_file():
        return package_root

    return cwd


def _print_lint_errors(errors: list[LintError]) -> None:
    for err in errors:
        print(str(err), file=sys.stderr)
    print(f"Found {len(errors)} Bash 3.2 lint/safety error(s).", file=sys.stderr)


def build_main(argv: Sequence[str] | None = None) -> int:
    """CLI entrypoint for `macos-maint-build`."""
    parser = argparse.ArgumentParser(
        prog="macos-maint-build",
        description="Bundle modular Bash 3.2 sources into dist/datto-rmm-macos-maintenance.sh.",
    )
    parser.add_argument(
        "--project-dir",
        default=None,
        help="Path to automation/macos/system-maintenance (auto-detected if omitted).",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="Verify dist/ artifacts are up to date and pass Bash 3.2 lint without writing.",
    )
    parser.add_argument(
        "--shellcheck",
        action="store_true",
        help="Also run shellcheck if installed on PATH.",
    )
    args = parser.parse_args(list(argv) if argv is not None else None)

    project_dir = resolve_project_dir(args.project_dir)

    try:
        result = build_bundle(project_dir, check_only=args.check)
    except BundleError as exc:
        print(f"Build error: {exc}", file=sys.stderr)
        return 1

    errors = lint_all(project_dir, include_shellcheck=args.shellcheck)
    if errors:
        _print_lint_errors(errors)
        return 1

    action = "Bundle check passed" if args.check else "Built"
    print(
        f"{action}: {result.bundle_path} ({result.size_bytes} bytes), "
        f"{result.compact_bundle_path} ({result.compact_size_bytes} bytes), "
        f"and {result.spec_path} (sha256={result.source_sha256[:12]})"
    )
    return 0


def lint_main(argv: Sequence[str] | None = None) -> int:
    """CLI entrypoint for `macos-maint-lint`."""
    parser = argparse.ArgumentParser(
        prog="macos-maint-lint",
        description="Check shell scripts for Bash 3.2 compatibility and macOS/Datto RMM safety.",
    )
    parser.add_argument(
        "--project-dir",
        default=None,
        help="Path to automation/macos/system-maintenance (auto-detected if omitted).",
    )
    parser.add_argument(
        "--shellcheck",
        action="store_true",
        help="Also run shellcheck if installed on PATH.",
    )
    parser.add_argument(
        "files",
        nargs="*",
        help="Optional explicit shell script files to lint.",
    )
    args = parser.parse_args(list(argv) if argv is not None else None)

    errors: list[LintError] = []
    if args.files:
        for raw_path in args.files:
            path = Path(raw_path)
            if not path.is_file():
                print(f"Lint error: file not found: {path}", file=sys.stderr)
                return 1
            errors.extend(lint_file(path, include_shellcheck=args.shellcheck))
        checked_label = f"{len(args.files)} file(s)"
    else:
        project_dir = resolve_project_dir(args.project_dir)
        errors.extend(lint_all(project_dir, include_shellcheck=args.shellcheck))
        checked_label = f"project {project_dir}"

    if errors:
        _print_lint_errors(errors)
        return 1

    print(f"Bash 3.2 lint passed ({checked_label}).")
    return 0
