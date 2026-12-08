# Datto RMM Operator Setup Runbook: macOS System Cleanup & Maintenance

This guide walks Managed Service Provider (MSP) administrators through deploying, configuring, securing, piloting, and troubleshooting the **`macos-system-maintenance`** Datto RMM component (v1.0.0) across mixed macOS fleets (**macOS 11 Big Sur Intel x86_64** through **macOS 26 Tahoe ARM64 native / Rosetta 2**).

---

## Table of Contents

1. [Component Creation in Datto RMM (Dual-Artifact Build)](#1-component-creation-in-datto-rmm-dual-artifact-build)
2. [Component Input Variables (All 23 Inputs)](#2-component-input-variables-all-23-inputs)
3. [CLI Flags for Ad-Hoc / Local Execution](#3-cli-flags-for-ad-hoc--local-execution)
4. [Tiered Maintenance Profile Comparison](#4-tiered-maintenance-profile-comparison)
5. [Privacy Preferences Policy Control (PPPC) / Full Disk Access Setup](#5-privacy-preferences-policy-control-pppc--full-disk-access-setup)
6. [Datto RMM User-Defined Field (UDF) Reporting](#6-datto-rmm-user-defined-field-udf-reporting)
7. [Recommended Scheduling & 3-Stage Pilot Rollout Checklist](#7-recommended-scheduling--3-stage-pilot-rollout-checklist)
8. [Exit Codes, Local Logs & Troubleshooting](#8-exit-codes-local-logs--troubleshooting)

---

## 1. Component Creation in Datto RMM (Dual-Artifact Build)

`macos-maint-build` generates a **Dual-Artifact Build** in `dist/` alongside a machine-readable component spec. Both scripts execute the exact same Bash 3.2 runtime code with zero external dependencies and byte-identical runtime behavior:

| Artifact | Size / Budget | Format & Mechanism | When to Use (MSP Guidance) |
| --- | --- | --- | --- |
| **`dist/datto-rmm-macos-maintenance.compact.sh`** *(Recommended for inline UI)* | ~58 KB (`59,069` bytes; `< 64 KB` / `65,536` B limit) | Self-extracting Bash 3.2 wrapper containing deterministic `gzip` + 76-col `base64` payload. Decodes via native macOS `base64` (`--decode` / `-D` / `-d`) and `gzip -dc` into a `0700` `mktemp` file with `EXIT`/`INT`/`TERM` trap cleanup and executes `/bin/bash` (no `eval`). | **Use this when pasting directly into the Datto RMM Component Script editor**, or whenever your Datto RMM instance enforces strict inline script-body byte/character limits (~64 KB / ~65,535 chars). |
| **`dist/datto-rmm-macos-maintenance.sh`** | ~211 KB (`211,080` bytes; `< 256 KB` / `262,144` B limit) | Readable, plain-text concatenated Bash 3.2 script (`00_`–`90_` modules with banner comments). | **Use this for security/compliance review, plain-text source audit, diffing**, or deployment methods/attachments without a 64 KB inline script-body cap. |
| **`dist/datto-rmm-component-spec.json`** | ~5.8 KB (`5,753` bytes) | JSON metadata (`bundle_file`, `compact_bundle_file`, `source_sha256`, `exit_codes`, and all 23 `input_variables`). | Reference during automated component validation or CI verification. |

### Step-by-Step Setup

1. Before uploading, ensure all three `dist/` artifacts are freshly built and verified from the monorepo root:
   ```bash
   uv run macos-maint-build --check
   ```
   *(If `dist/` is missing or stale, regenerate with `uv run macos-maint-build`.)*
2. In the Datto RMM Web Portal, navigate to **Automation → Components → Create Component** (New UI) or **Components → New Component**.
3. Configure the component metadata:
   - **Name**: `macOS System Cleanup & Maintenance`
   - **Category**: `Scripts` (or your MSP macOS Maintenance category)
   - **Icon / Description**: `Headless multi-user macOS cleanup, APFS snapshot thinning, and maintenance (macOS 11–26, ARM64/Intel; GPL-3.0-or-later)`
   - **Script Type**: **`Shell (Unix, macOS)`**
   - **Target Operating Systems**: `macOS`
   - **Run As**: Default (`root` — Datto RMM macOS agent executes `Shell (Unix, macOS)` components as `root`; live cleanup requires `root`, while `dryRun=true` / `AuditOnly` can also be tested unprivileged).
4. Choose the appropriate build artifact per the table above (`dist/datto-rmm-macos-maintenance.compact.sh` for inline Datto RMM script-body limits, or `dist/datto-rmm-macos-maintenance.sh` if your environment permits 256 KB plain-text scripts), copy its **entire** contents verbatim, and paste them into the component **Script** editor.
   - Do **not** wrap the script in another subshell, strip the leading `#!/bin/bash` shebang, or reformat whitespace inside the compact base64 payload.
5. Add all **23 Component Input Variables** exactly as listed in Section 2 below (case-sensitive names!).
6. Save the component and assign an initial **Test / Pilot** level before broad fleet rollout.

---

## 2. Component Input Variables (All 23 Inputs)

Datto RMM exports every Component Input Variable as an environment variable to `/bin/bash`. Create all **23** variables in the Datto RMM Component **Variables** tab with the exact **Name**, **Type**, **Options / Values**, and **Default** values below (matching `INPUT_VARIABLES` in `bundler.py` / `dist/datto-rmm-component-spec.json`).

| # | Variable Name | Datto Type | Options (if Selection) | Default | Description & Operator Notes |
| --- | --- | --- | --- | --- | --- |
| 1 | `maintenanceProfile` | `Selection` | `AuditOnly`, `Conservative`, `Standard`, `Deep`, `Developer` | `Conservative` | Overall maintenance aggressiveness and cleanup profile (case-insensitive). Invalid values fail immediately with exit code `1`. |
| 2 | `dryRun` | `Boolean` | — | `false` | Report planned actions and potential savings without modifying files or UDFs. Forced to `true` when `maintenanceProfile` is `AuditOnly`. |
| 3 | `targetUsers` | `String` | — | `ALL` | Target local user homes: `ALL` (UID >= 500, skipping service accounts), `CONSOLE` (active `/dev/console` owner), `NONE` (system scope only), or comma-separated usernames (e.g. `alice,bob`). |
| 4 | `minAgeDays` | `String` | — | `7` | Minimum file age in days (`>= 0`) before log or eligible artifact entries are removed. System caches use profile-tuned thresholds (`14d` Conservative, `7d` Standard/Developer/AuditOnly, `1d` Deep). |
| 5 | `cleanSystemCaches` | `Selection` | `profile`, `true`, `false` | `profile` | Clean system-level caches and temporary files (`/Library/Caches` non-Apple/non-MDM, `/private/tmp`, `/private/var/tmp`, aborted `idleassetsd` downloads). `profile` resolves to enabled for all profiles. |
| 6 | `cleanBrowserCaches` | `Selection` | `profile`, `true`, `false` | `profile` | Clean Safari, Chrome, Edge, Brave, Firefox, Arc, and Vivaldi caches (never touches bookmarks, cookies, history, or saved logins; skips running browsers). `profile` enables for `Standard`, `Deep`, `Developer`, `AuditOnly`. |
| 7 | `cleanAppCaches` | `Selection` | `profile`, `true`, `false` | `profile` | Clean third-party application caches and containers (Slack, Teams, Zoom, Office, Adobe Media Cache, Figma, Notion, Discord, Spotify, VS Code, Cursor; skips running apps). `profile` enables for `Standard`, `Deep`, `Developer`, `AuditOnly`. |
| 8 | `cleanDevCaches` | `Selection` | `profile`, `true`, `false` | `profile` | Clean Xcode `DerivedData`/`ModuleCache`, `xcrun simctl delete unavailable`, Homebrew, `npm`/`pnpm`/`yarn`/`bun`, `pip`/`uv`/`poetry`, `go`, `cargo`, `gradle`/`maven`/`CocoaPods`/`composer`, and Docker prune. `profile` enables full suite for `Developer` and `AuditOnly` (note: `Deep` runs a safe Clang/Homebrew subset when `profile` is selected). |
| 9 | `cleanTrashDays` | `String` | — | `0` | Prune user `~/.Trash` items older than `N` days (`0` disables Trash cleanup; requires FDA; never touches `/Volumes/*/.Trashes`). Note: in CLI/raw env usage when unset/empty, `Deep` defaults to `30`; in Datto RMM UI where `"0"` is pre-filled, set to `30` (or clear `"0"`) if Trash pruning is desired under `Deep`. |
| 10 | `thinLocalSnapshots` | `Selection` | `profile`, `true`, `false` | `profile` | Thin APFS local Time Machine snapshots when no network volume is mounted and Time Machine is idle. `profile` enables for `Standard`, `Deep`, and `Developer`. |
| 11 | `snapshotTargetGB` | `String` | — | `10` | Target space in GB (`>= 1`) to reclaim when thinning APFS local snapshots. Note: when unset/empty, `Deep` defaults to `25`; in Datto RMM UI where `"10"` is pre-filled, set to `25` (or clear `"10"`) if larger thinning is desired under `Deep`. |
| 12 | `flushDnsCache` | `Selection` | `profile`, `true`, `false` | `profile` | Flush macOS DNS cache via `dscacheutil -flushcache` and `killall -HUP mDNSResponder`. `profile` enables for `Conservative`, `Standard`, `Deep`, and `Developer` (disabled for `AuditOnly`). |
| 13 | `skipDnsOnVpn` | `Boolean` | — | `true` | Skip DNS cache flush when an active VPN tunnel interface (`utun*`, `ipsec*`, `ppp*` with an IPv4/INET address) is detected. Strongly recommended `true` for remote endpoints. |
| 14 | `rebuildCachesAndLs` | `Selection` | `profile`, `true`, `false` | `profile` | Safely refresh QuickLook cache (`qlmanage -r cache`), run LaunchServices garbage collection (`lsregister -gc`, never `-kill`), and run legacy `periodic` on macOS 11–15 (`UNAVAILABLE` on macOS 26+). `profile` enables for `Conservative`, `Standard`, `Deep`, and `Developer`. |
| 15 | `resetFontCache` | `Boolean` | — | `false` | Reset macOS font caches via `atsutil` (`databases -remove`, `server -shutdown`, `server -ping`). Enable only when troubleshooting font corruption. |
| 16 | `verifyDiskVolume` | `Boolean` | — | `false` | Run non-destructive `diskutil verifyVolume` on the root volume (automatically skipped if on battery power; note `diskutil` may briefly pause APFS I/O on large disks). |
| 17 | `purgeMemory` | `Boolean` | — | `false` | Run macOS `purge` to reclaim inactive disk cache memory. Generally unnecessary on modern Apple Silicon unified memory unless troubleshooting cache pressure. |
| 18 | `cleanMacOsInstallers` | `Boolean` | — | `false` | Remove stale `Install macOS*.app` bundles under `/Applications` and `/macOS Install Data` (only when Software Update is idle). Keep `false` on machines staging OS upgrades. |
| 19 | `customExclusions` | `String` | — | `""` | Comma-separated or newline-separated path globs to exclude from cleanup (e.g. `/Users/*/Library/Caches/com.vendor.app,/Library/Caches/CustomApp*`). Evaluated with symlink-resolved ancestor/descendant overlap checks. |
| 20 | `maxRuntimeSec` | `String` | — | `900` | Maximum script runtime budget in seconds (`>= 30`, default 15 minutes) before graceful section/user termination. Increase to `1200`–`1800` for `Developer` workstations with large Xcode/Docker trees. |
| 21 | `udfSlot` | `String` | — | `""` | Optional Datto RMM UDF slot (`2`–`300`; empty disables UDF writes). **Slot `1` / `Custom1` is strictly reserved by Datto Ransomware Detection and is rejected with a warning.** |
| 22 | `writeLocalLog` | `Boolean` | — | `true` | Write detailed execution logs to `/Library/Logs/DattoRMM-MacMaintenance/` (automatically rotates to keep the 10 newest logs). |
| 23 | `failOnWarning` | `Boolean` | — | `false` | Exit with code `2` instead of `0` when non-fatal warnings occur (useful for alerting monitors once pilot tuning is complete). |

---

## 3. CLI Flags for Ad-Hoc / Local Execution

When running either `dist/datto-rmm-macos-maintenance.sh` or `dist/datto-rmm-macos-maintenance.compact.sh` directly over SSH, Datto RMM Quick Job overrides, or local testing on a Mac, CLI flags override environment variables:

```bash
sudo /bin/bash dist/datto-rmm-macos-maintenance.compact.sh \
  --profile Standard \
  --dry-run \
  --users CONSOLE \
  --min-age 7 \
  --udf-slot 15 \
  --fail-on-warning
```

Supported flags:
- `--profile <AuditOnly|Conservative|Standard|Deep|Developer>`
- `--dry-run`
- `--users <ALL|CONSOLE|NONE|user1,user2>`
- `--min-age <days>`
- `--udf-slot <2..300>`
- `--fail-on-warning`
- `--no-local-log`
- `-h`, `--help`, `-V`, `--version`

---

## 4. Tiered Maintenance Profile Comparison

When individual `Selection` variables are left at `profile`, `maintenanceProfile` controls every subsystem as follows:

| Capability / Scope | `AuditOnly` | `Conservative` *(Default)* | `Standard` | `Deep` | `Developer` |
| --- | --- | --- | --- | --- | --- |
| **Execution Mode** | Forced Dry-Run (read-only) | Live | Live | Live | Live |
| **System Caches (`/Library/Caches`, temp, `idleassetsd`)** | Scan only (`>=7d`) | Yes (`>=14d`) | Yes (`>=7d`) | Yes (`>=1d`) | Yes (`>=7d`) |
| **System/User Logs, ASL, QuickLook Thumbnails, Shell Residue** | Scan only | Yes | Yes | Yes | Yes |
| **Browser Caches** *(Safari, Chrome, Edge, Brave, Firefox, Arc, Vivaldi)* | Scan only | No | Yes | Yes | Yes |
| **3rd-Party App Caches** *(Slack, Teams, Zoom, Office, Adobe, Figma, Notion, etc.)* | Scan only | No | Yes | Yes | Yes |
| **Saved App State & Incomplete Downloads** | Scan only | No | Yes | Yes | Yes |
| **Sandboxed Containers & Group Containers** *(FDA-gated)* | Scan only | No | Yes | Yes | Yes |
| **Mail Downloads** *(FDA-gated, `>=30d`)* | Scan only | No | No | Yes | No |
| **User `~/.Trash` Pruning** *(FDA-gated)* | No (`0`) | No (`0`) | No (`0`) | Optional (`30d` if `cleanTrashDays` unset; `0` if Datto default `0`) | No (`0`) |
| **APFS Local Snapshot Thinning (`tmutil`)** | No | No | Yes (`10 GB`) | Yes (`10 GB` Datto default / `25 GB` if unset) | Yes (`10 GB`) |
| **Rosetta 2 Update Bundle** *(ARM64 + SW Update idle)* | No | No | No | Yes | Yes |
| **Failed Time Machine `.inProgress` Backups** | No | No | No | Yes | No |
| **Developer Safe Subset** *(Clang module cache + Homebrew user cache)* | Included in full scan | No | No | Yes | Included in full suite |
| **Full Developer Suite** *(Brew, Xcode, `simctl`, npm/pip/uv/cargo/go/Docker)* | Scan only | No | No | No | Yes |
| **DNS Cache Flush** *(VPN-guarded)* | No | Yes | Yes | Yes | Yes |
| **QuickLook Refresh, `lsregister -gc`, Legacy `periodic` (11–15)** | No | Yes | Yes | Yes | Yes |
| **Read-Only LaunchAgent/Daemon & Spotlight Audit** | Yes | Yes | Yes | Yes | Yes |

### Permanent Built-In Safety Exclusions (Always Protected Across All Profiles)

Even under `Deep` or `Developer`, the script **never** removes or modifies:
- Enterprise RMM, MDM, Security, and EDR paths/agents: `centrastage`, `datto`, `kaseya`, `aem`, `huntress`, `crowdstrike`, `sentinel`, `sentinelone`, `jamf`, `kandji`, `mosyle`, `munki`, `microsoft.autoupdate`, `defender`, `wdav`, `sophos`, `malwarebytes`, `carbonblack`, `cbdefense`, `okta`, `1password`.
- Active PowerLog databases (`/private/var/db/powerlog`), `Install*.log`, and `com.apple.*` entries in `/Library/Caches` and `/Library/Logs`.
- Critical macOS system roots (`/System`, `/usr`, `/bin`, `/sbin`, `/etc`, `/var/db`, `/Library/Preferences`, top-level `/Users`, `/Applications`).
- Browser bookmarks, cookies, history, Local Storage, IndexedDB, saved passwords, SSH keys, and keychains.
- Live application caches when the parent app process is running (`ps`) or holds an open file / SQLite `-wal`/`-shm` handle (`lsof`).
- Any path matching `customExclusions` (including symlink-resolved ancestors and descendants) or any symlink/TOCTOU escape outside user homes.

---

## 5. Privacy Preferences Policy Control (PPPC) / Full Disk Access Setup

Because this script runs headlessly via the Datto RMM agent (`AEM Agent`), macOS Transparency, Consent, and Control (TCC) protects several user directories (`~/Library/Containers`, `~/Library/Group Containers`, Handoff `shared-pasteboard`, `~/Library/Mail`, Safari WebKit caches, and `~/.Trash`) unless **Full Disk Access (`SystemPolicyAllFiles`)** is granted via MDM.

### Target Agent Identity for MDM PPPC Payload

Configure a **Privacy Preferences Policy Control (`com.apple.TCC.configuration-profile-policy`)** profile in your MDM (Jamf Pro, Kandji, Mosyle, Addigy, Microsoft Intune, etc.):

- **App / Bundle Identifier**: `com.centrastage.tray`
- **Display / Process Name**: `AEM Agent`
- **Apple Developer Team ID**: `9SE992588M`
- **Code Requirement**: Use your MDM's Team ID + Identifier verification or obtain the exact designated code requirement on a test endpoint with:
  ```bash
  codesign -dr - "/Applications/AEM Agent.app"
  ```
  *(If your Datto RMM macOS agent deployment also executes scripts via a helper binary in `/usr/local/share/CentraStage` or `/opt`, verify `codesign -dr -` on that binary and include an additional PPPC rule if required by your Datto RMM agent version.)*
- **Permission (`Services` → `SystemPolicyAllFiles`)**: **`Allow`** (`Allowed = true`)

### macOS 26 Tahoe / macOS 27 Declarative Device Management (DDM) Notes

- On **macOS 26 Tahoe** and upcoming **macOS 27**, Apple continues transitioning configuration management toward **Declarative Device Management (DDM)** status reporting and tighter TCC enforcement for background/non-interactive agents.
- **PPPC payloads (`SystemPolicyAllFiles`)** must be delivered by a **supervised / MDM-enrolled** server; local unsigned `.mobileconfig` installs or user-approved MDM profiles without supervision cannot silently grant Full Disk Access on modern macOS.
- When migrating MDM policies to DDM on macOS 26/27 pilot devices, confirm `AEM Agent` (`com.centrastage.tray`, Team ID `9SE992588M`) retains `SystemPolicyAllFiles = Allow` in **System Settings → Privacy & Security → Full Disk Access** and verify `FDA Status: GRANTED` in the script output.

### Graceful Degradation When FDA Is Not Yet Deployed

If an endpoint does **not** yet have Full Disk Access deployed:
- The script probes readability of `/Library/Application Support/com.apple.TCC/TCC.db` (`HOST_FDA_STATUS=DENIED` vs `GRANTED`) without triggering any interactive GUI prompt or blocking the agent.
- When `HOST_FDA_STATUS=DENIED`:
  - Sandboxed `~/Library/Containers`, `~/Library/Group Containers`, Handoff `shared-pasteboard`, Mail Downloads, and `~/.Trash` are **cleanly skipped** (`SKIPPED [TCC]`).
  - System caches, logs, temp directories, third-party browsers (Chrome/Edge/Brave/Firefox/Arc/Vivaldi), third-party apps (Slack/Teams/Zoom/Adobe/VS Code/etc.), developer caches, APFS snapshot thinning, DNS flush, and LaunchServices GC **still execute normally**.
  - The run finishes cleanly (exit code `0`) and reports `FDA Status: DENIED` in both StdOut and UDF output so MSP technicians can identify endpoints missing PPPC coverage.

---

## 6. Datto RMM User-Defined Field (UDF) Reporting

The script can optionally write a concise single-line health & telemetry summary (truncated to `<= 255` characters) into a Datto RMM **User-Defined Field (UDF)** so you can track disk savings, macOS versions, and warnings across device views and filters.

### Reserved Slot Warning

> [!CAUTION]
> **NEVER use UDF slot `1` (`Custom1`).**
> Datto RMM reserves **UDF 1 (`Custom1`)** exclusively for **Datto Ransomware Detection**.
> Both the project linter (`bash32_lint.py`) and the runtime script refuse writes to `udfSlot=1` (emitting a warning and disabling UDF output for that run). Always select an unused slot between **`2` and `300`** (for example, `15`).

### How UDF Persistence Works on macOS

1. Choose an unused UDF slot (`2`–`300`) in Datto RMM (**Setup → Global Settings → User-Defined Fields** or Account/Site UDF labels) and give it a friendly label such as `Mac Maintenance Status`.
2. Set the component input variable `udfSlot` to that number (e.g. `15`). Leave `udfSlot` empty (`""`) to disable UDF writes.
3. At the end of a **live** run (`dryRun=false` and `maintenanceProfile != AuditOnly`), the script locates `/var/root/.mono/registry/.../values.xml`, XML-escapes the summary string (`&`, `<`, `>`, `"`, `'`), preserves all sibling `<value>` elements, and updates `<value name="Custom15" type="string">...</value>` **atomically** via `mktemp` + `mv`.
4. In `dryRun=true` or `AuditOnly`, `values.xml` is never modified; instead, the script logs:
   ```text
   [DRY-RUN] Would write Datto UDF slot 15: DRYRUN 2026-12-08 | macOS 26.1 arm64 | Standard | Freed 3.4 GB | Free 184.2 GB | Warn 0
   ```

### Example UDF Summary Formats

- **Clean Live Run**:
  ```text
  OK 2026-12-08 | macOS 26.1 arm64 | Standard | Freed 3.4 GB | Free 184.2 GB | Warn 0
  ```
- **Run with Non-Fatal Warnings**:
  ```text
  WARN 2026-12-08 | macOS 11.7.10 x86_64 | Conservative | Freed 412.0 MB | Free 64.5 GB | Warn 1
  ```
- **Dry-Run Preview (logged only, not written to `values.xml`)**:
  ```text
  DRYRUN 2026-12-08 | macOS 26.1 arm64 | AuditOnly | Freed 2.1 GB | Free 180.8 GB | Warn 0
  ```

---

## 7. Recommended Scheduling & 3-Stage Pilot Rollout Checklist

### Recommended Datto RMM Job Scheduling Patterns

| Policy / Target Group | Profile | Schedule | Key Variable Overrides |
| --- | --- | --- | --- |
| **Monthly Fleet Storage Audit** | `AuditOnly` | Monthly, 1st Sunday 02:00 local | `dryRun=true`, `writeLocalLog=true` |
| **General Corporate Workstations** | `Conservative` | Weekly, Sunday 03:00 local | `skipDnsOnVpn=true`, `udfSlot=15` |
| **Storage-Constrained Endpoints** | `Standard` | Bi-weekly or triggered via low-disk monitor alert | `minAgeDays=7`, `thinLocalSnapshots=true`, `udfSlot=15` |
| **Engineering / Creative Macs** | `Developer` | Bi-weekly, Wednesday 02:00 local | `maxRuntimeSec=1800`, `skipDnsOnVpn=true`, `udfSlot=15` |
| **Shared Lab / Classroom Macs** | `Standard` | Weekly off-hours | `targetUsers=CONSOLE` (or `ALL`), `cleanTrashDays=30` |

> **Offline / Laptop Policy Tip**: Configure Datto RMM Scheduled Jobs with **"Run if missed"** enabled (or trigger on next check-in) for laptops that sleep overnight; `maxRuntimeSec` (default `900`) and the atomic lock (`/var/run/datto-mac-maint.lock`) ensure overlapping runs or wake events stay bounded and safe.

### 3-Stage Pilot Rollout Checklist

#### Stage 1 — Dry-Run & Audit Pilot (Week 1)
- [ ] Verify `uv run macos-maint-build --check` passes and paste `dist/datto-rmm-macos-maintenance.compact.sh` (recommended for inline UI limits; or `dist/datto-rmm-macos-maintenance.sh` where permitted) into Datto RMM.
- [ ] Select **5–10 pilot Macs** covering:
  - macOS 26 Tahoe ARM64 native (and Rosetta 2 if applicable)
  - macOS 11–15 Intel `x86_64` (if present in fleet)
  - Endpoints on corporate VPN and endpoints off VPN
  - At least one endpoint with PPPC FDA deployed and one without
- [ ] Run with `maintenanceProfile=AuditOnly` (or `Conservative` + `dryRun=true`) and `udfSlot=15`.
- [ ] Confirm in Datto RMM Job **StdOut**:
  - Exit code is `0`
  - Zero files deleted (`Mode: DRY-RUN`)
  - `HOST_FDA_STATUS` matches expectation (`GRANTED` vs `DENIED` with graceful `SKIPPED [TCC]`)
  - Active VPN endpoints show DNS flush `SKIPPED` when `skipDnsOnVpn=true`
  - UDF dry-run preview line is formatted as expected and `values.xml` was untouched

#### Stage 2 — Conservative Live Pilot (Weeks 2–3)
- [ ] Run on an **IT / internal pilot group (15–25 Macs)** with `maintenanceProfile=Conservative`, `dryRun=false`, `udfSlot=15`, `writeLocalLog=true`.
- [ ] Confirm UDF `Custom15` populates accurately in the Datto RMM Device Summary portal.
- [ ] Inspect `/Library/Logs/DattoRMM-MacMaintenance/` on pilot endpoints and confirm log rotation and zero unintended deletions.
- [ ] Verify all MSP tools and security agents (Datto RMM/AEM, Kaseya, Huntress, CrowdStrike, SentinelOne, Jamf/Kandji) remain healthy and untouched.
- [ ] Add any client-specific vendor cache globs to `customExclusions` if needed.

#### Stage 3 — Staged Fleet Rollout (`Standard` / `Developer`)
- [ ] Create Datto RMM **Device Filters** separating engineering/developer Macs (Xcode/Homebrew/Docker) from general workstations.
- [ ] Roll out `Standard` (or `Conservative`) in waves (**25% → 50% → 100%** of sites).
- [ ] Roll out `Developer` with `maxRuntimeSec=1800` to engineering device filters.
- [ ] Optionally enable `failOnWarning=true` if your NOC monitors exit code `2` via Datto RMM Alerting / PSA ticketing.

---

## 8. Exit Codes, Local Logs & Troubleshooting

### Exit Codes

| Exit Code | Meaning | Datto RMM Interpretation & Recommended Action |
| --- | --- | --- |
| **`0`** | **Success** | Maintenance, `dryRun=true`, or `AuditOnly` completed cleanly without fatal errors. Also returned when non-fatal warnings occur if `failOnWarning=false` (default). |
| **`1`** | **Fatal Failure** | Invalid input variable (e.g., unknown `maintenanceProfile` or invalid `udfSlot`), live run invoked without `root` (`EUID != 0`), lock acquisition failure (concurrent run active), or runtime budget exceeded / fatal command failure. Inspect StdOut / StdErr and `/Library/Logs/DattoRMM-MacMaintenance/`. |
| **`2`** | **Warning** | Execution completed, one or more non-fatal warnings were recorded (e.g., `udfSlot=1` rejected, `values.xml` missing, mutable parent directory skipped), **and** `failOnWarning=true`. |

### Local Log Directory & Rotation

- **Path**: `/Library/Logs/DattoRMM-MacMaintenance/`
- **Behavior**: Enabled by default (`writeLocalLog=true`). Every run writes a timestamped plain-text log file and automatically rotates the directory to retain the **10 most recent** log files.
- **Test-mode overrides**: Under automated testing (`RMM_TEST_MODE=1`), `RMM_LOCAL_LOG_DIR` and `RMM_LOCK_DIR` are automatically scoped inside `RMM_TEST_ROOT`.

### Troubleshooting Matrix

| Symptom / Log Message | Likely Cause | Resolution |
| --- | --- | --- |
| `SKIPPED [TCC]` on Containers / Mail / Trash; `FDA Status: DENIED` | MDM PPPC (`SystemPolicyAllFiles`) has not yet been granted to `AEM Agent` (`com.centrastage.tray`, Team ID `9SE992588M`). | Deploy the MDM PPPC profile (Section 5). Non-TCC tasks still succeed in the meantime. |
| `UNAVAILABLE [MAINT] periodic command not present (removed in macOS 26+)` | Endpoint is running macOS 26 Tahoe or newer, where Apple removed `/usr/sbin/periodic`. | Expected behavior — no action required. LaunchServices GC (`lsregister -gc`) and QuickLook refresh still run. |
| `SKIPPED [SNAPSHOTS] Skipped tmutil while network volume is mounted` | An SMB/AFP/NFS share is mounted (or Time Machine is actively running), so APFS snapshot thinning is blocked for safety. | Expected safety behavior; snapshots will be thinned on the next run when shares are unmounted and Time Machine is idle. |
| `SKIPPED [MAINT] DNS flush skipped (active VPN)` | Active `utun*`/`ipsec*`/`ppp*` tunnel detected and `skipDnsOnVpn=true`. | Expected protection to avoid dropping split/corporate VPN DNS resolvers. Set `skipDnsOnVpn=false` only if intentional. |
| `Refusing udfSlot=1 (reserved by Datto Ransomware Detection)` | `udfSlot` was set to `1`. | Change `udfSlot` to an unused slot between `2` and `300`. |
| `Datto values.xml not found; skipping UDF write` | Datto RMM agent Mono registry `values.xml` does not exist yet on this host (or non-standard install). | Verify `/var/root/.mono/registry/*/values.xml` exists on the host or leave `udfSlot` empty (`""`). |
| `Live mode requires root privileges (EUID=0)` (Exit `1`) | Script ran interactively as a standard user without `sudo` or `--dry-run`. | Run via Datto RMM (`root`), prefix with `sudo`, or pass `--dry-run` / `--profile AuditOnly`. |
| Lock failure at `/var/run/datto-mac-maint.lock` (Exit `1`) | Another maintenance run is currently active (or an orphaned lock exists if a job was hard-killed). | Wait for the active job to finish; stale PID locks are automatically cleared if the recorded PID is no longer alive. |
| Budget exceeded near `maxRuntimeSec` | Large Xcode `DerivedData`, Docker cache, or slow disk I/O exceeded `900` seconds. | Increase `maxRuntimeSec` (e.g. `1800`) on `Developer` or large-disk device filters. |
