"""Deterministic shell module bundler and Datto RMM component spec generator."""

from __future__ import annotations

import base64
import gzip
import hashlib
import json
import re
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Any

__all__ = [
    "BUNDLE_FILENAME",
    "COMPACT_BUNDLE_FILENAME",
    "BundleError",
    "BundleResult",
    "EXPECTED_PREFIXES",
    "INPUT_VARIABLES",
    "MAX_COMPACT_BYTES",
    "MAX_RECOMMENDED_BYTES",
    "SPEC_FILENAME",
    "UPSTREAM_MOLE_COMMIT",
    "VERSION",
    "build_bundle",
    "build_component_spec",
    "discover_modules",
    "render_bundle",
    "render_compact_bundle",
]

EXPECTED_PREFIXES: tuple[str, ...] = (
    "00_",
    "10_",
    "20_",
    "30_",
    "40_",
    "50_",
    "60_",
    "70_",
    "80_",
    "90_",
)
UPSTREAM_MOLE_COMMIT = "bc64b137bc0df71345d4cb058eaf3f0105686d14"
VERSION = "1.0.0"
MAX_RECOMMENDED_BYTES = 262144
MAX_COMPACT_BYTES = 65536
BUNDLE_FILENAME = "datto-rmm-macos-maintenance.sh"
COMPACT_BUNDLE_FILENAME = "datto-rmm-macos-maintenance.compact.sh"
SPEC_FILENAME = "datto-rmm-component-spec.json"

_MODULE_FILE_RE = re.compile(r"^[0-9]{2}_.*\.sh$")
_SHEBANG_RE = re.compile(r"^#!\s*(?:/bin/bash|/usr/bin/env\s+bash)\b")

INPUT_VARIABLES: tuple[dict[str, Any], ...] = (
    {
        "name": "maintenanceProfile",
        "type": "Selection",
        "default": "Conservative",
        "options": ["AuditOnly", "Conservative", "Standard", "Deep", "Developer"],
        "description": "Overall maintenance aggressiveness and cleanup profile.",
    },
    {
        "name": "dryRun",
        "type": "Boolean",
        "default": False,
        "description": "Report planned actions and potential savings without modifying files.",
    },
    {
        "name": "targetUsers",
        "type": "String",
        "default": "ALL",
        "description": (
            "Target local user homes ('ALL', 'CONSOLE', 'NONE', or comma-separated usernames)."
        ),
    },
    {
        "name": "minAgeDays",
        "type": "String",
        "default": "7",
        "description": "Minimum file age in days before cache or log artifacts are removed.",
    },
    {
        "name": "cleanSystemCaches",
        "type": "Selection",
        "default": "profile",
        "options": ["profile", "true", "false"],
        "description": "Clean system-level caches and temporary files.",
    },
    {
        "name": "cleanBrowserCaches",
        "type": "Selection",
        "default": "profile",
        "options": ["profile", "true", "false"],
        "description": "Clean Safari, Chrome, Edge, Firefox, and Arc caches.",
    },
    {
        "name": "cleanAppCaches",
        "type": "Selection",
        "default": "profile",
        "options": ["profile", "true", "false"],
        "description": "Clean third-party application caches and containers.",
    },
    {
        "name": "cleanDevCaches",
        "type": "Selection",
        "default": "profile",
        "options": ["profile", "true", "false"],
        "description": "Clean Xcode DerivedData, Homebrew, npm, pnpm, pip, uv, and Cargo caches.",
    },
    {
        "name": "cleanTrashDays",
        "type": "String",
        "default": "0",
        "description": "Prune Trash items older than N days ('0' disables Trash cleanup).",
    },
    {
        "name": "thinLocalSnapshots",
        "type": "Selection",
        "default": "profile",
        "options": ["profile", "true", "false"],
        "description": "Thin APFS local Time Machine snapshots when appropriate.",
    },
    {
        "name": "snapshotTargetGB",
        "type": "String",
        "default": "10",
        "description": "Target space in GB to reclaim when thinning APFS local snapshots.",
    },
    {
        "name": "flushDnsCache",
        "type": "Selection",
        "default": "profile",
        "options": ["profile", "true", "false"],
        "description": "Flush macOS DNS cache via dscacheutil and mDNSResponder.",
    },
    {
        "name": "skipDnsOnVpn",
        "type": "Boolean",
        "default": True,
        "description": "Skip DNS cache flush when an active VPN tunnel interface is detected.",
    },
    {
        "name": "rebuildCachesAndLs",
        "type": "Selection",
        "default": "profile",
        "options": ["profile", "true", "false"],
        "description": "Rebuild macOS system caches and LaunchServices database safely.",
    },
    {
        "name": "resetFontCache",
        "type": "Boolean",
        "default": False,
        "description": "Reset macOS font caches via atsutil.",
    },
    {
        "name": "verifyDiskVolume",
        "type": "Boolean",
        "default": False,
        "description": "Run non-destructive diskutil verifyVolume on the root volume.",
    },
    {
        "name": "purgeMemory",
        "type": "Boolean",
        "default": False,
        "description": "Run macOS purge to reclaim inactive disk cache memory.",
    },
    {
        "name": "cleanMacOsInstallers",
        "type": "Boolean",
        "default": False,
        "description": "Remove stale macOS installer bundles under /Applications.",
    },
    {
        "name": "customExclusions",
        "type": "String",
        "default": "",
        "description": "Comma-separated or newline-separated path globs to exclude from cleanup.",
    },
    {
        "name": "maxRuntimeSec",
        "type": "String",
        "default": "900",
        "description": "Maximum script runtime budget in seconds before graceful termination.",
    },
    {
        "name": "udfSlot",
        "type": "String",
        "default": "",
        "description": "Optional Datto RMM UDF slot (2-300; slot 1/Custom1 is reserved).",
    },
    {
        "name": "writeLocalLog",
        "type": "Boolean",
        "default": True,
        "description": "Write detailed execution logs to /Library/Logs/DattoRMM-MacMaintenance/.",
    },
    {
        "name": "failOnWarning",
        "type": "Boolean",
        "default": False,
        "description": "Exit with code 2 instead of 0 when non-fatal warnings occur.",
    },
)


class BundleError(RuntimeError):
    """Raised when bundling fails or `--check` detects missing/stale outputs."""


@dataclass(frozen=True)
class BundleResult:
    """Result summary produced by `build_bundle`."""

    bundle_path: Path
    compact_bundle_path: Path
    spec_path: Path
    source_files: tuple[Path, ...]
    source_sha256: str
    size_bytes: int
    compact_size_bytes: int
    oversized: bool
    compact_oversized: bool
    up_to_date: bool


def discover_modules(project_dir: Path) -> tuple[Path, ...]:
    """Discover and validate ordered `src/shell/[0-9][0-9]_*.sh` modules."""
    shell_dir = project_dir / "src" / "shell"
    if not shell_dir.is_dir():
        raise BundleError(f"Shell module directory does not exist: {shell_dir}")

    modules = tuple(
        sorted(
            (
                path
                for path in shell_dir.iterdir()
                if path.is_file() and _MODULE_FILE_RE.match(path.name)
            ),
            key=lambda p: p.name,
        )
    )
    if not modules:
        raise BundleError(f"No numbered shell modules ([0-9][0-9]_*.sh) found in {shell_dir}")

    missing_prefixes = [
        prefix
        for prefix in EXPECTED_PREFIXES
        if not any(path.name.startswith(prefix) for path in modules)
    ]
    if missing_prefixes:
        raise BundleError(
            f"Missing required shell module prefix(es) in {shell_dir}: "
            f"{', '.join(missing_prefixes)}"
        )

    return modules


def _strip_leading_shebang(lines: list[str]) -> tuple[str | None, list[str]]:
    if lines and _SHEBANG_RE.match(lines[0]):
        return lines[0].strip(), lines[1:]
    return None, lines


def render_bundle(modules: tuple[Path, ...]) -> tuple[str, str]:
    """Concatenate shell modules deterministically and return `(bundle_text, source_sha256)`."""
    shebang = "#!/bin/bash"
    payload_sections: list[str] = []

    for idx, mod_path in enumerate(modules):
        raw_text = mod_path.read_text(encoding="utf-8").replace("\r\n", "\n")
        lines = raw_text.splitlines()
        found_shebang, body_lines = _strip_leading_shebang(lines)
        if idx == 0 and found_shebang:
            shebang = "#!/bin/bash" if "bash" in found_shebang else found_shebang

        while body_lines and not body_lines[0].strip():
            body_lines.pop(0)
        while body_lines and not body_lines[-1].strip():
            body_lines.pop()

        body_text = "\n".join(body_lines)
        section = (
            f"# === MODULE: {mod_path.name} ===\n{body_text}"
            if body_text
            else f"# === MODULE: {mod_path.name} ==="
        )
        payload_sections.append(section)

    payload = "\n\n".join(payload_sections) + "\n"
    source_sha256 = hashlib.sha256(payload.encode("utf-8")).hexdigest()

    header = "\n".join(
        [
            shebang,
            f"# Build Version: {VERSION}",
            f"# Source SHA-256: {source_sha256}",
            f"# Upstream Base: tw93/Mole @ {UPSTREAM_MOLE_COMMIT}",
            "",
        ]
    )
    return header + payload, source_sha256


def render_compact_bundle(bundle_text: str, source_sha256: str) -> str:
    """Wrap `bundle_text` in a deterministic, Bash 3.2 self-extracting gzip/base64 script."""
    gz_bytes = gzip.compress(bundle_text.encode("utf-8"), compresslevel=9, mtime=0)
    b64_payload = base64.encodebytes(gz_bytes).decode("ascii").strip()

    wrapper_lines = [
        "#!/bin/bash",
        "# Datto RMM macOS System Cleanup & Maintenance (Compact Self-Extracting Bundle)",
        "# Copyright (C) tw93/Mole contributors and Datto RMM port contributors",
        "# License: GPL-3.0-or-later (GNU General Public License v3.0 or later)",
        f"# Upstream Base: tw93/Mole @ {UPSTREAM_MOLE_COMMIT}",
        f"# Build Version: {VERSION}",
        f"# Source SHA-256: {source_sha256}",
        "",
        "set -uo pipefail",
        "export BASH_SILENCE_DEPRECATION_WARNING=1",
        "",
        '_rmm_payload=""',
        "_rmm_cleanup() {",
        '    if [[ -n "${_rmm_payload:-}" && -f "$_rmm_payload" ]]; then',
        '        rm -f "$_rmm_payload"',
        "    fi",
        "}",
        "trap '_rmm_cleanup' EXIT INT TERM",
        "",
        '_rmm_tmp_dir="${TMPDIR:-/tmp}"',
        '_rmm_tmp_dir="${_rmm_tmp_dir%/}"',
        'if [[ -z "$_rmm_tmp_dir" ]]; then',
        '    _rmm_tmp_dir="/tmp"',
        "fi",
        '_rmm_payload="$(mktemp "${_rmm_tmp_dir}/.datto-rmm-macos-maint.XXXXXX")" || {',
        '    echo "ERROR: Failed to create temporary file for payload extraction." >&2',
        "    exit 1",
        "}",
        'chmod 0700 "$_rmm_payload" || exit 1',
        "",
        '_rmm_b64_flag=""',
        "for _rmm_flag in --decode -D -d; do",
        '    if printf \'dGVzdA==\' | base64 "$_rmm_flag" >/dev/null 2>&1; then',
        '        _rmm_b64_flag="$_rmm_flag"',
        "        break",
        "    fi",
        "done",
        'if [[ -z "$_rmm_b64_flag" ]]; then',
        '    echo "ERROR: No compatible base64 decode flag (--decode, -D, -d) found." >&2',
        "    exit 1",
        "fi",
        "",
        'base64 "$_rmm_b64_flag" <<\'__RMM_GZIP_B64_PAYLOAD__\' | gzip -dc > "$_rmm_payload"',
        b64_payload,
        "__RMM_GZIP_B64_PAYLOAD__",
        "_rmm_dec_rc=$?",
        'if [[ "$_rmm_dec_rc" -ne 0 || ! -s "$_rmm_payload" ]]; then',
        '    echo "ERROR: Failed to decode/decompress maintenance script payload." >&2',
        "    exit 1",
        "fi",
        "",
        "if [[ $# -gt 0 ]]; then",
        '    /bin/bash "$_rmm_payload" "$@"',
        "else",
        '    /bin/bash "$_rmm_payload"',
        "fi",
        "_rmm_rc=$?",
        'exit "$_rmm_rc"',
        "",
    ]
    return "\n".join(wrapper_lines)


def build_component_spec(source_sha256: str) -> dict[str, Any]:
    """Construct the Datto RMM component specification dictionary."""
    return {
        "name": "datto-rmm-macos-maintenance",
        "display_name": "macOS System Cleanup & Maintenance (Datto RMM)",
        "version": VERSION,
        "license": "GPL-3.0-or-later",
        "upstream_base": f"tw93/Mole@{UPSTREAM_MOLE_COMMIT}",
        "script_type": "Shell (Unix, macOS)",
        "shell": "/bin/bash",
        "bundle_file": BUNDLE_FILENAME,
        "compact_bundle_file": COMPACT_BUNDLE_FILENAME,
        "source_sha256": source_sha256,
        "target_platforms": [
            "macOS 26 Tahoe ARM64 (full)",
            "macOS 11 Big Sur Intel x86_64 (best-effort)",
        ],
        "exit_codes": {
            "0": "Success (maintenance, dry-run, or audit-only completed cleanly)",
            "1": "Failure (fatal configuration, prerequisite, runtime budget, or command error)",
            "2": "Warning (non-fatal warnings occurred and failOnWarning=true)",
        },
        "input_variables": list(INPUT_VARIABLES),
    }


def build_bundle(project_dir: Path, check_only: bool = False) -> BundleResult:
    """Build or verify `dist/` bundle scripts and component spec JSON."""
    project_dir = project_dir.resolve()
    modules = discover_modules(project_dir)
    bundle_text, source_sha256 = render_bundle(modules)
    bundle_bytes = bundle_text.encode("utf-8")

    compact_text = render_compact_bundle(bundle_text, source_sha256)
    compact_bytes = compact_text.encode("utf-8")

    spec = build_component_spec(source_sha256)
    spec_text = json.dumps(spec, indent=2) + "\n"
    spec_bytes = spec_text.encode("utf-8")

    dist_dir = project_dir / "dist"
    bundle_path = dist_dir / BUNDLE_FILENAME
    compact_bundle_path = dist_dir / COMPACT_BUNDLE_FILENAME
    spec_path = dist_dir / SPEC_FILENAME

    size_bytes = len(bundle_bytes)
    compact_size_bytes = len(compact_bytes)
    oversized = size_bytes > MAX_RECOMMENDED_BYTES
    compact_oversized = compact_size_bytes > MAX_COMPACT_BYTES

    if oversized:
        print(
            f"WARNING: Generated bundle {bundle_path} is {size_bytes} bytes "
            f"(exceeds {MAX_RECOMMENDED_BYTES} bytes / 256 KB recommended limit).",
            file=sys.stderr,
        )
    if compact_oversized:
        print(
            f"WARNING: Generated compact bundle {compact_bundle_path} is "
            f"{compact_size_bytes} bytes "
            f"(exceeds {MAX_COMPACT_BYTES} bytes / 64 KB recommended limit).",
            file=sys.stderr,
        )

    if check_only:
        stale_reasons: list[str] = []
        if not bundle_path.is_file():
            stale_reasons.append(f"missing {bundle_path}")
        elif bundle_path.read_bytes() != bundle_bytes:
            stale_reasons.append(f"out-of-date {bundle_path}")

        if not compact_bundle_path.is_file():
            stale_reasons.append(f"missing {compact_bundle_path}")
        elif compact_bundle_path.read_bytes() != compact_bytes:
            stale_reasons.append(f"out-of-date {compact_bundle_path}")

        if not spec_path.is_file():
            stale_reasons.append(f"missing {spec_path}")
        elif spec_path.read_bytes() != spec_bytes:
            stale_reasons.append(f"out-of-date {spec_path}")

        if stale_reasons:
            raise BundleError(
                "Bundle check failed ("
                + "; ".join(stale_reasons)
                + "). Run `macos-maint-build` to regenerate dist/ artifacts."
            )

        return BundleResult(
            bundle_path=bundle_path,
            compact_bundle_path=compact_bundle_path,
            spec_path=spec_path,
            source_files=modules,
            source_sha256=source_sha256,
            size_bytes=size_bytes,
            compact_size_bytes=compact_size_bytes,
            oversized=oversized,
            compact_oversized=compact_oversized,
            up_to_date=True,
        )

    dist_dir.mkdir(parents=True, exist_ok=True)
    bundle_path.write_bytes(bundle_bytes)
    bundle_path.chmod(0o755)
    compact_bundle_path.write_bytes(compact_bytes)
    compact_bundle_path.chmod(0o755)
    spec_path.write_bytes(spec_bytes)

    return BundleResult(
        bundle_path=bundle_path,
        compact_bundle_path=compact_bundle_path,
        spec_path=spec_path,
        source_files=modules,
        source_sha256=source_sha256,
        size_bytes=size_bytes,
        compact_size_bytes=compact_size_bytes,
        oversized=oversized,
        compact_oversized=compact_oversized,
        up_to_date=True,
    )
