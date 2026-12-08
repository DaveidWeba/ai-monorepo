# ADR 0002: RMM & Endpoint Automation Directory Structure and Scripting Stacks

- **Status**: Accepted
- **Date**: 2026-12-07
- **Supersedes / Extends**: [ADR 0001](0001-monorepo-structure.md)

## Context

`ai-monorepo` is expanding to host production RMM and endpoint automation projects (starting with Datto RMM macOS cleanup & maintenance and expanding to Windows PowerShell, Linux, and cross-platform fleet automation). Placing endpoint RMM scripts under `tools/` conflates internal monorepo developer scripts with production MSP/endpoint deliverables, and flat `<category>/<name>` paths make macOS vs. Windows organization harder as projects grow (for example, `system-maintenance` existing for both macOS and Windows).

Additionally, lighter Bash (`sh`) and PowerShell (`ps1`) automation components benefit from first-class registration and verification in `just check` without requiring a TypeScript, Python, Rust, or Go wrapper when one is not needed.

## Decision

1. **Add top-level `automation/` category grouped by OS platform**:
   - `automation/macos/<slug>`
   - `automation/windows/<slug>`
   - `automation/linux/<slug>`
   - `automation/cross-platform/<slug>`
   - Shared libraries reusable across multiple automation projects continue to live in root `packages/` (preserving ADR 0001's single library boundary).
2. **Extend `projects.json` schema with `platform` and platform-prefixed unique names**:
   - Add `"automation"` to `category` and add `"platform"` (`macos`, `windows`, `linux`, `cross-platform`), required iff `category == "automation"`.
   - `just new automation/<platform> <slug> <stack>` scaffolds into `automation/<platform>/<slug>` and registers the project as `<platform>-<slug>` (unless `<slug>` already has that prefix) so `automation/macos/system-maintenance` (`macos-system-maintenance`) and `automation/windows/system-maintenance` (`windows-system-maintenance`) coexist cleanly in the global registry and `uv`/`cargo` workspaces.
   - Track RMM vendor targets (e.g. `datto-rmm`, `intune`, `jamf`) via `tags` so vendor-agnostic OS grouping remains clean.
3. **Add native `sh` and `ps1` stacks**:
   - Extend `docs/projects.schema.json`, `scripts/sync-registry.py`, `scripts/new-project.py`, and `scripts/run-project.py` with `sh` and `ps1` stacks plus starter templates under `templates/sh/` and `templates/ps1/`.
   - `sh` checks run `bash -n` (plus `shellcheck` / `bats` / `tests/test_*.sh` when available).
   - `ps1` checks validate UTF-8 and run PowerShell AST parsing / `Invoke-Pester` when `pwsh` is available, degrading gracefully with a warning on hosts without `pwsh`.
   - Complex multi-module scripts that need deterministic bundling, custom static linting, and cross-OS hermetic `pytest` mocks may continue using `stack: "py"` while outputting zero-dependency `dist/` scripts.

## Consequences

- **Positive**: Clear separation between internal repo `tools/` and production endpoint `automation/`; collision-free OS-grouped layout for macOS, Windows, Linux, and cross-platform RMM components; native `just check` support for `sh` and `ps1`.
- **Tradeoff**: `projects.json` and `scripts/sync-registry.py` validate two path shapes (`<category>/<name>` for `apps`/`packages`/`tools` and `automation/<platform>/<slug>` for `automation`).
