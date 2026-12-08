# Automation & RMM Projects (`automation/`)

This directory hosts endpoint automation scripts, maintenance suites, and RMM components (Datto RMM, Intune, Jamf, NinjaOne, etc.) organized by target OS platform.

## Directory Layout

```text
automation/
├── macos/           macOS components & scripts (Bash 3.2, Zsh, Python-bundled shell)
├── windows/         Windows components & scripts (PowerShell 5.1/7+, Batch, Python-bundled PS1)
├── linux/           Linux server & workstation automation (POSIX sh, Bash, Python)
└── cross-platform/  Multi-OS automation, RMM API orchestrators, and fleet utilities
```

> Reusable libraries shared by multiple automation projects belong in root [`packages/`](../packages/), per [ADR 0001](../docs/decisions/0001-monorepo-structure.md) and [ADR 0002](../docs/decisions/0002-automation-rmm-structure.md).

## Scaffolding a New Automation Project

Use `just new` from the repository root so `projects.json`, `PROJECTS.md`, native workspaces, and local `AGENTS.md` stay in sync:

```bash
# macOS Bash component (native sh stack)
just new automation/macos disk-health-check sh "Datto RMM macOS APFS & SMART health monitor"

# Windows PowerShell component (native ps1 stack)
just new automation/windows system-maintenance ps1 "Datto RMM Windows cleanup & maintenance script"

# Complex multi-module component with Python bundler + pytest harness (py stack)
just new automation/windows patch-remediation py "Windows Update & CBS repair component for Datto RMM"

# Cross-platform RMM API / fleet utility
just new automation/cross-platform datto-audit-export ts "Export Datto RMM site audit summaries"
```

Project names in `projects.json` are automatically prefixed with `<platform>-` (e.g. `automation/windows/system-maintenance` registers as `windows-system-maintenance`) so macOS, Windows, and Linux counterparts never collide.

## Recommended Internal Project Convention

Every RMM automation project under `automation/<platform>/<slug>/` should follow this predictable structure:

```text
automation/<platform>/<slug>/
├── AGENTS.md           Local operating guide, safety invariants, and commands
├── .gitignore          Includes `!dist/` & `!dist/*` when committing ready-to-paste bundles
├── LICENSE / NOTICE    License & upstream attribution (when derived from OSS)
├── src/                Source modules (e.g. src/shell/*.sh, src/ps1/*.ps1, or bundler pkg)
├── dist/               Self-contained, ready-to-paste RMM script(s) + component-spec.json
├── docs/               RMM import guide, input variable tables, PPPC/EDR/rollout checklists
└── tests/              Hermetic unit/mock tests (pytest, bats/sh, or Pester)
```

## Non-Negotiable RMM Production Standards

1. **Zero external runtime dependencies**: Deployed endpoint scripts must rely only on built-in OS runtimes (`/bin/bash` 3.2.57 + macOS system tools; Windows PowerShell 5.1+ / native Win32/CIM tools on Windows) unless explicitly documented as an orchestrator.
2. **Headless & privileged safety**: RMM agents run non-interactively as `root` (macOS/Linux) or `NT AUTHORITY\SYSTEM` (Windows). Never prompt for TTY input; always defend against user-planted symlink / TOCTOU privilege escalation when touching user profile directories.
3. **Permanent RMM / MDM / EDR exclusions**: Never delete caches, logs, services, or state belonging to Datto RMM (`CentraStage` / `AEM Agent` / `Kaseya`), Huntress, CrowdStrike, SentinelOne, Defender, Jamf, Kandji, Intune, or other security/management agents.
4. **Datto RMM UDF Slot 1 protection**: Never write to Datto RMM UDF 1 (`Custom1`), which is reserved by Datto Ransomware Detection. Only write to admin-configured slots `2`–`300` (opt-in, off by default).
5. **Dry-run / AuditOnly first**: Every destructive or state-mutating script must support `dryRun=true` (and ideally a read-only `AuditOnly` profile) with deterministic exit codes (`0` success, `1` fatal/config error, `2` warning when `failOnWarning=true`).
