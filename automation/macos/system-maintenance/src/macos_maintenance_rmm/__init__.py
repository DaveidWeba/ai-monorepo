"""Self-contained Datto RMM macOS system cleanup and maintenance tooling."""

from __future__ import annotations

from macos_maintenance_rmm.bash32_lint import (
    LintError,
    is_shellcheck_available,
    lint_all,
    lint_content,
    lint_file,
    run_shellcheck,
)
from macos_maintenance_rmm.bundler import (
    BUNDLE_FILENAME,
    COMPACT_BUNDLE_FILENAME,
    EXPECTED_PREFIXES,
    INPUT_VARIABLES,
    MAX_COMPACT_BYTES,
    MAX_RECOMMENDED_BYTES,
    SPEC_FILENAME,
    UPSTREAM_MOLE_COMMIT,
    VERSION,
    BundleError,
    BundleResult,
    build_bundle,
    build_component_spec,
    discover_modules,
    render_bundle,
    render_compact_bundle,
)
from macos_maintenance_rmm.cli import build_main, lint_main, resolve_project_dir

__version__ = VERSION

__all__ = [
    "BUNDLE_FILENAME",
    "BundleError",
    "BundleResult",
    "COMPACT_BUNDLE_FILENAME",
    "EXPECTED_PREFIXES",
    "INPUT_VARIABLES",
    "LintError",
    "MAX_COMPACT_BYTES",
    "MAX_RECOMMENDED_BYTES",
    "SPEC_FILENAME",
    "UPSTREAM_MOLE_COMMIT",
    "VERSION",
    "__version__",
    "build_bundle",
    "build_component_spec",
    "build_main",
    "discover_modules",
    "is_shellcheck_available",
    "lint_all",
    "lint_content",
    "lint_file",
    "lint_main",
    "render_bundle",
    "render_compact_bundle",
    "resolve_project_dir",
    "run_shellcheck",
]
