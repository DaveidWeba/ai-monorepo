# macos-system-maintenance

> Self-contained Datto RMM macOS system cleanup and maintenance script (macOS 11-26, ARM64/Intel)

- **Path**: `automation/macos/system-maintenance`
- **Category**: `automation`
- **Platform**: `macos`
- **Stack**: `py` (build/lint/test tooling) + Apple `/bin/bash` 3.2.57 (runtime component output)
- **License**: `GPL-3.0-or-later` (see [`LICENSE`](LICENSE) and [`NOTICE`](NOTICE))

## Overview

`automation/macos/system-maintenance` produces deterministic, zero-dependency, single-file macOS cleanup and maintenance scripts designed for unattended `root` execution as a Datto RMM `Shell (Unix, macOS)` component across managed fleets from macOS 11 Big Sur (Intel `x86_64`) through macOS 26 Tahoe (`arm64` native and Rosetta 2).

The project uses a **dual-layer architecture** with a **dual-artifact build**:

1. **Python Development, Linting, Bundling & Testing Layer (`src/macos_maintenance_rmm/`, `tests/`)**
   - Python >= 3.12 package (`hatchling`) registered as a workspace member in the root `pyproject.toml`.
   - Implements a static Bash 3.2 + macOS/Datto safety linter (`bash32_lint.py`), deterministic shell module bundler and component spec generator (`bundler.py`), CLI entrypoints (`cli.py`), and a hermetic `pytest` mock-macOS harness (`tests/`).
2. **Pure Bash 3.2 Runtime Layer (`src/shell/` -> `dist/*.sh`)**
   - Modular Bash 3.2.57 source modules (`00_` through `90_`) that run strictly with macOS built-in userland tools (plus optional user-installed developer CLIs when enabled) and zero third-party runtime dependencies.
   - `bundler.py` builds three deterministic artifacts (no wall-clock build timestamps):
     - `dist/datto-rmm-macos-maintenance.sh` (~211 KB / `211,080` bytes, `0o755`, `< 256 KB` limit) — readable, plain-text concatenated Bash 3.2 script for source audit and unrestricted environments.
     - `dist/datto-rmm-macos-maintenance.compact.sh` (~58 KB / `59,069` bytes, `0o755`, `< 64 KB` limit) — deterministic `gzip` (`mtime=0`) + 76-col `base64` self-extracting Bash 3.2 wrapper using native macOS `base64` (`--decode`/`-D`/`-d`) and `gzip -dc` with a secure `0700` `mktemp` file + `EXIT`/`INT`/`TERM` trap cleanup, zero external dependencies, and byte-identical runtime behavior for Datto RMM's strict inline script-body size limits.
     - `dist/datto-rmm-component-spec.json` — machine-readable Datto RMM component metadata (`bundle_file`, `compact_bundle_file`, `source_sha256`, `exit_codes`, and all 23 `INPUT_VARIABLES`).

Operator deployment and configuration instructions live in [`docs/DATTO-RMM-SETUP.md`](docs/DATTO-RMM-SETUP.md).

## Module Map

### Bash 3.2 Runtime Modules (`src/shell/`)

Modules are discovered in lexicographical order (`00_`–`90_` prefixes are all required by `bundler.py`):

- `src/shell/00_header_config.sh` — Shebang, GPLv3 header & attributions, safe `PATH` initialization (preserving `RMM_TEST_MODE=1` shim precedence), 23 Datto RMM environment variables and CLI flag parsing (`parse_args_and_config`), validation, and profile resolution (`AuditOnly`, `Conservative`, `Standard`, `Deep`, `Developer`).
- `src/shell/10_core_logging_and_env.sh` — Test-root path mapping (`rmm_path`, `rmm_strip_test_root`, `rmm_euid`), plain-text logging (`[YYYY-MM-DD HH:MM:SS UTC] [LEVEL] [SECTION]`), `/Library/Logs/DattoRMM-MacMaintenance/` init & 10-file rotation, atomic `mkdir` locking (`/var/run/datto-mac-maint.lock`), runtime budget tracking, OS/architecture/Rosetta detection, disk space helpers, and telemetry counters.
- `src/shell/20_core_timeout_and_probes.sh` — Process-group timeout execution (`gtimeout`/`timeout` -> `/usr/bin/perl` `POSIX::setsid` -> shell fallback), TCC Full Disk Access (`TCC.db`) probe, mounted network volume check, AC power probe (`pmset`), active VPN probe (`ifconfig`), Time Machine status (`tmutil`), Software Update check, and `lsregister` discovery.
- `src/shell/30_core_safety_and_file_ops.sh` — BSD `stat` wrappers, critical macOS & permanent Enterprise RMM/MDM/EDR exclusions, `PureMac`-style symlink-resolved ancestor/descendant `customExclusions` checks, mutable-ancestor & component-by-component symlink (`TOCTOU`) rejection, running-process (`ps`) and open-handle (`lsof`) / SQLite `-wal`/`-shm` checks, safe removal wrappers, and `run_as_user` (`sudo -n -u "#<uid>"`).
- `src/shell/40_clean_system.sh` — System caches (`/Library/Caches`), system logs / ASL / DiagnosticReports, `/private/tmp` & `/private/var/tmp`, aborted `idleassetsd` downloads, conditional ARM64 Rosetta update bundle cleanup, opt-in macOS installer cleanup, failed Time Machine backups, and APFS local snapshot thinning.
- `src/shell/50_clean_users_and_apps.sh` — Target user enumeration (`ALL`, `CONSOLE`, `NONE`, comma list via `dscl` / `stat`), user logs, QuickLook thumbnail cache, shell residue, user caches, Saved Application State, incomplete downloads, running-process-gated browser & app caches, FDA-gated sandboxed containers/group containers/Mail Downloads/Trash, and per-user dev cleanup delegation.
- `src/shell/60_clean_developer.sh` — System Homebrew cleanup (`/opt/homebrew` and `/usr/local`, preserving active bin symlinks), safe dev subset (Clang module cache, Homebrew user cache), and full `Developer` cleanup (Xcode `DerivedData`/`ModuleCache`/`iOS Device Logs`, `xcrun simctl delete unavailable`, `npm`/`pnpm`/`yarn`/`bun`, `pip`/`uv`/`poetry`, `go`, `cargo`, `gradle`/`maven`/`CocoaPods`/`composer`, Docker prune, Playwright/MCP caches).
- `src/shell/70_optimize_maintenance.sh` — Static maintenance catalog: VPN-aware DNS flush (`dscacheutil` + `killall -HUP mDNSResponder`), QuickLook cache refresh (`qlmanage -r cache`), LaunchServices GC (`lsregister -gc`), legacy `periodic` (macOS 11–15 only; `UNAVAILABLE` on macOS 26+), read-only LaunchAgent/Daemon & Spotlight audits, plus opt-in `atsutil`, `purge`, and AC-gated `diskutil verifyVolume`.
- `src/shell/80_datto_reporting.sh` — Pure-Bash `xml_escape`, Datto RMM UDF (`values.xml`) slot `2`–`300` atomic write via `mktemp` + `mv` (`<= 255` chars), and plain-text Datto RMM StdOut/log summary block.
- `src/shell/90_main.sh` — `main` orchestrator, live-mode root check, lock/trap lifecycle, exit-code selection (`0`/`1`/`2`), and `RMM_SOURCE_ONLY=1` guard for unit tests.

### Python Tooling & Generated Artifacts

- [`src/macos_maintenance_rmm/__init__.py`](src/macos_maintenance_rmm/__init__.py) — Package root exporting `__version__` (`1.0.0`) and public APIs.
- [`src/macos_maintenance_rmm/bash32_lint.py`](src/macos_maintenance_rmm/bash32_lint.py) — `LintError`, `lint_content`, `lint_file` (with `bash -n`), `lint_all` (validates `src/shell/*.sh` plus both `dist/*.sh` bundles), and optional `run_shellcheck`.
- [`src/macos_maintenance_rmm/bundler.py`](src/macos_maintenance_rmm/bundler.py) — `INPUT_VARIABLES` (23 Datto RMM inputs), `discover_modules`, `render_bundle`, `render_compact_bundle`, `build_component_spec`, and `build_bundle`.
- [`src/macos_maintenance_rmm/cli.py`](src/macos_maintenance_rmm/cli.py) — `build_main` (`macos-maint-build`) and `lint_main` (`macos-maint-lint`).
- `dist/datto-rmm-macos-maintenance.sh` — Deterministic readable plain-text Bash 3.2 script (`0o755`, ~211 KB / `211,080` bytes, `MAX_RECOMMENDED_BYTES = 262144` / 256 KB).
- `dist/datto-rmm-macos-maintenance.compact.sh` — Deterministic gzip+base64 self-extracting Bash 3.2 wrapper (`0o755`, ~58 KB / `59,069` bytes, `MAX_COMPACT_BYTES = 65536` / 64 KB).
- `dist/datto-rmm-component-spec.json` — Generated Datto RMM component metadata (`bundle_file`, `compact_bundle_file`, `source_sha256`, `exit_codes`) & 23 `input_variables` spec.
- `tests/` — Hermetic `pytest` suite (`conftest.py` `MockMacOS` harness, `test_bundler_and_lint.py`, `test_macos_compatibility.py`, `test_safety_guards.py`, `test_profiles_and_datto_rmm.py`).
- [`LICENSE`](LICENSE), [`NOTICE`](NOTICE), [`docs/DATTO-RMM-SETUP.md`](docs/DATTO-RMM-SETUP.md) — GPLv3 license, provenance/attributions, and MSP setup runbook.

## Commands

Run from repository root (`/home/antigravity/DaveidWeba/ai-monorepo`):

- **Build bundle & component spec**: `uv run macos-maint-build`
- **Verify `dist/` artifacts are up to date (deterministic check)**: `uv run macos-maint-build --check`
- **Lint all shell modules & `dist/` bundle (Bash 3.2 + safety + `bash -n`)**: `uv run macos-maint-lint` (pass `--shellcheck` if `shellcheck` is installed)
- **Run project tests (`pytest`)**: `uv run --package macos-system-maintenance pytest automation/macos/system-maintenance/tests`
- **Run Python lint (`ruff`)**: `uv run ruff check automation/macos/system-maintenance`
- **Run full project check (pytest + ruff)**: `just project-check macos-system-maintenance`
- **Run full monorepo verification (registry + all projects)**: `just check`
- **Verify monorepo registry sync**: `just check-registry`

> Whenever `src/shell/*.sh` or `bundler.py` changes, run `uv run macos-maint-build` and verify `uv run macos-maint-build --check` and `uv run macos-maint-lint` pass cleanly before finishing.

## Dependencies & Contracts

- Declared in `/projects.json` (`depends_on: []`) and `automation/macos/system-maintenance/pyproject.toml` (`dependencies = []`).
- **23 Input Variables Contract**: `INPUT_VARIABLES` in [`bundler.py`](src/macos_maintenance_rmm/bundler.py), `00_header_config.sh`, `dist/datto-rmm-component-spec.json`, and [`docs/DATTO-RMM-SETUP.md`](docs/DATTO-RMM-SETUP.md) must stay 100% synchronized.
- **Test Harness Contract (`RMM_TEST_MODE=1`, `RMM_SOURCE_ONLY=1`)**: Shell modules map root-anchored paths through `rmm_path`, preserve caller `PATH` prefixes when `RMM_TEST_MODE=1`, use bare command names (`mount`, `sudo`, `purge`, `stat`, etc.) so `MockMacOS` shims intercept them, read `RMM_TEST_MOCK_EUID` / `DATTO_UDF_XML_PATH` / `RMM_LOCAL_LOG_DIR` / `RMM_LOCK_DIR`, and guard `main` execution when `RMM_SOURCE_ONLY=1`.

## Non-Negotiable Invariants & Gotchas

1. **Strict Apple `/bin/bash` 3.2.57 syntax**: macOS ships `/bin/bash` 3.2.57 under GPLv2. NEVER use Bash 4+/5+ features (`declare -A`/`typeset -A`, `declare -n`/`local -n`/`typeset -n`, `mapfile`/`readarray`, `${var,,}`/`${var^^}`/`${var,}`/`${var^}`, `|&`, `&>>`, `;&`, `;;&`, `wait -n`, `shopt -s globstar`, `EPOCHSECONDS`/`EPOCHREALTIME`, negative array indexing `${arr[-1]}`). Under `set -uo pipefail`, always guard array expansions with `[[ ${#arr[@]} -gt 0 ]]` and avoid `set -e` (handle errors explicitly).
2. **Zero external runtime dependencies**: The bundled script must run on stock macOS 11–26 using only macOS system built-ins (`/bin/bash`, `/usr/bin/perl`, `sw_vers`, `uname`, `sysctl`, `dscl`, `df`, `du`, `find`, `stat`, `ps`, `lsof`, `mount`, `tmutil`, `pmset`, `ifconfig`, `dscacheutil`, `killall`, `qlmanage`, `atsutil`, `mdutil`, `diskutil`, `plutil`, `mktemp`, `mv`, `rm`, `mkdir`, `chmod`, `sudo`) plus optional user-installed dev CLIs when present and enabled.
3. **BSD/macOS command portability**:
   - Use BSD `stat -f%u`, `stat -f%Lp`, `stat -f%m`, and `stat -f%Su`.
   - Always pass an explicit template to `mktemp` (`mktemp "${dir}/.tmp.XXXXXX"`).
   - Use `find -P` with `-maxdepth` before predicates (never GNU-only `-printf` or `-regextype`).
   - Never use `sed -i` (differs between BSD and GNU; use `mktemp` + `mv`), never use `eval` on variable expansion, and never write literal `rm -rf /`.
4. **Permanent Enterprise MDM/EDR/RMM exclusion list**: Never remove or alter paths matching `centrastage`, `datto`, `kaseya`, `aem`, `huntress`, `crowdstrike`, `sentinel`, `sentinelone`, `jamf`, `kandji`, `mosyle`, `munki`, `microsoft.autoupdate`, `defender`, `wdav`, `sophos`, `malwarebytes`, `carbonblack`, `cbdefense`, `okta`, `1password`, active PowerLog (`/private/var/db/powerlog`), `com.apple.*` caches/logs under `/Library/`, or `Install*.log`.
5. **Datto RMM UDF slot 1 reservation**: UDF slot `1` (`Custom1`) is reserved by Datto Ransomware Detection. `bash32_lint.py` rejects hardcoded `Custom1` writes (`datto-reserved-udf-custom1`), runtime configuration rejects `udfSlot=1` with a non-fatal warning while disabling UDF output, and only integer slots `2`–`300` are allowed.
6. **macOS 26 Tahoe removals**:
   - `periodic` was removed in macOS 26+; probe with `command -v periodic` and record `UNAVAILABLE` cleanly on Tahoe rather than failing.
   - `lsregister -kill` was removed in macOS 26 Tahoe; `bash32_lint.py` enforces `macos26-removed-lsregister-kill`. Always invoke `lsregister -gc`.
7. **Bundle determinism & size budgets**: Never inject build-time wall-clock timestamps into `dist/` artifacts (and keep `gzip.compress(..., mtime=0)` in `render_compact_bundle`). Keep `dist/datto-rmm-macos-maintenance.sh` under `MAX_RECOMMENDED_BYTES` (`262144` bytes / 256 KB) and `dist/datto-rmm-macos-maintenance.compact.sh` under `MAX_COMPACT_BYTES` (`65536` bytes / 64 KB).
8. **GPLv3 compliance**: Preserve [`LICENSE`](LICENSE), [`NOTICE`](NOTICE), and upstream provenance headers (`tw93/Mole @ bc64b137bc0df71345d4cb058eaf3f0105686d14` + MIT/Apache-2.0 attributions) in both `src/shell/` and generated `dist/` outputs.
