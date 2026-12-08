"""Pytest fixtures and hermetic MockMacOS harness for testing macos-system-maintenance."""

from __future__ import annotations

import json
import os
import shlex
import subprocess
from collections.abc import Sequence
from pathlib import Path
from typing import Any

import pytest
from macos_maintenance_rmm.bundler import BUNDLE_FILENAME, discover_modules, render_bundle

PROJECT_DIR = Path(__file__).resolve().parents[1]

_STANDARD_MACOS_DIRS: tuple[str, ...] = (
    "System/Volumes/Data",
    "System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/"
    "LaunchServices.framework/Versions/A/Support",
    "Library/Caches",
    "Library/Logs/DiagnosticReports",
    "Library/Logs/DattoRMM-MacMaintenance",
    "Library/LaunchAgents",
    "Library/LaunchDaemons",
    "Library/Application Support/com.apple.TCC",
    "Library/Application Support/com.apple.idleassetsd/Customer/tmp",
    "Library/Apple/usr/share/rosetta",
    "private/tmp",
    "private/var/tmp",
    "private/var/log/asl",
    "private/var/db/powerlog",
    "private/var/root/.mono/registry/guid",
    "var/run",
    "var/log",
    "var/root/.mono/registry/guid",
    "Users",
    "Applications",
    "opt/homebrew/bin",
    "opt/homebrew/var/log",
    "usr/local/bin",
    "usr/local/var/log",
    "etc",
    "dev",
    "tmp",
)

_SHIM_LIB = """# Shared helper sourced by MockMacOS command shims.
log_mock_call() {
    local cmd="$1"
    shift
    if [[ -n "${MOCK_MACOS_CALLS_LOG:-}" ]]; then
        if [[ $# -gt 0 ]]; then
            printf '%s %s\\n' "$cmd" "$*" >> "$MOCK_MACOS_CALLS_LOG"
        else
            printf '%s\\n' "$cmd" >> "$MOCK_MACOS_CALLS_LOG"
        fi
    fi
}

cfg_val() {
    /usr/bin/jq -r "$1 // empty" "$MOCK_MACOS_CONFIG"
}

cfg_bool() {
    local v
    v="$(/usr/bin/jq -r "$1 // false" "$MOCK_MACOS_CONFIG")"
    [[ "$v" == "true" ]]
}

check_fail_cmd() {
    local cmd="$1"
    local code
    code="$(/usr/bin/jq -r --arg c "$cmd" '.fail_cmds[$c] // empty' "$MOCK_MACOS_CONFIG")"
    if [[ -n "$code" ]]; then
        return "$code"
    fi
    return 0
}
"""

_SHIM_SCRIPTS: dict[str, str] = {
    "sw_vers": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call sw_vers "$@"
case "${1:-}" in
    -productVersion)
        cfg_val '.product_version'
        ;;
    -buildVersion)
        cfg_val '.build_version'
        ;;
    -productName)
        printf 'macOS\\n'
        ;;
    *)
        printf 'ProductName:\\t\\tmacOS\\n'
        printf 'ProductVersion:\\t\\t%s\\n' "$(cfg_val '.product_version')"
        printf 'BuildVersion:\\t\\t%s\\n' "$(cfg_val '.build_version')"
        ;;
esac
""",
    "uname": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call uname "$@"
case "${1:-}" in
    -m)
        cfg_val '.uname_m'
        ;;
    -s)
        printf 'Darwin\\n'
        ;;
    *)
        /usr/bin/uname "$@"
        ;;
esac
""",
    "sysctl": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call sysctl "$@"
for arg in "$@"; do
    if [[ "$arg" == "sysctl.proc_translated" ]]; then
        jq_expr='if .proc_translated == null then "MISSING" else (.proc_translated | tostring) end'
        val="$(/usr/bin/jq -r "$jq_expr" "$MOCK_MACOS_CONFIG")"
        if [[ "$val" == "MISSING" ]]; then
            printf "sysctl: unknown oid 'sysctl.proc_translated'\\n" >&2
            exit 1
        fi
        printf '%s\\n' "$val"
        exit 0
    fi
done
if [[ "$*" == *"hw.memsize"* ]]; then
    printf '17179869184\\n'
    exit 0
fi
exit 0
""",
    "dscl": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call dscl "$@"
if [[ "${2:-}" == "-list" && "${3:-}" == "/Users" && "${4:-}" == "UniqueID" ]]; then
    /usr/bin/jq -r '.users | to_entries[] | "\\(.key)\\t\\(.value.uid)"' "$MOCK_MACOS_CONFIG"
    exit 0
fi
if [[ "${2:-}" == "-read" && "${3:-}" == /Users/* ]]; then
    uname="${3#/Users/}"
    attr="${4:-}"
    if ! /usr/bin/jq -e --arg u "$uname" '.users[$u] != null' "$MOCK_MACOS_CONFIG" >/dev/null; then
        printf '<dscl_cmd> DS Error: -14136 (eDSRecordNotFound)\\n' >&2
        exit 56
    fi
    case "$attr" in
        NFSHomeDirectory)
            home="$(/usr/bin/jq -r --arg u "$uname" '.users[$u].home' "$MOCK_MACOS_CONFIG")"
            printf 'NFSHomeDirectory: %s\\n' "$home"
            ;;
        UniqueID)
            uid="$(/usr/bin/jq -r --arg u "$uname" '.users[$u].uid' "$MOCK_MACOS_CONFIG")"
            printf 'UniqueID: %s\\n' "$uid"
            ;;
        *)
            exit 0
            ;;
    esac
    exit 0
fi
exit 1
""",
    "stat": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call stat "$@"
fmt=""
follow_opt=""
targets=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        -L)
            follow_opt="-L"
            shift
            ;;
        -f)
            shift
            fmt="${1:-}"
            shift || true
            ;;
        -f*)
            fmt="${1#-f}"
            shift
            ;;
        --)
            shift
            while [[ $# -gt 0 ]]; do
                targets+=("$1")
                shift
            done
            ;;
        -*)
            exec /usr/bin/stat "$@"
            ;;
        *)
            targets+=("$1")
            shift
            ;;
    esac
done

if [[ -z "$fmt" || ${#targets[@]} -eq 0 ]]; then
    exec /usr/bin/stat "$@"
fi

rc=0
for t in "${targets[@]}"; do
    case "$fmt" in
        %u)
            /usr/bin/stat ${follow_opt:+$follow_opt} -c '%u' "$t" || rc=$?
            ;;
        %Lp)
            /usr/bin/stat ${follow_opt:+$follow_opt} -c '%a' "$t" || rc=$?
            ;;
        %m)
            /usr/bin/stat ${follow_opt:+$follow_opt} -c '%Y' "$t" || rc=$?
            ;;
        %z)
            /usr/bin/stat ${follow_opt:+$follow_opt} -c '%s' "$t" || rc=$?
            ;;
        %Su)
            if [[ "$t" == */dev/console || "$t" == "/dev/console" ]]; then
                cu="$(cfg_val '.console_user')"
                if [[ -n "$cu" ]]; then
                    printf '%s\\n' "$cu"
                else
                    rc=1
                fi
            else
                /usr/bin/stat ${follow_opt:+$follow_opt} -c '%U' "$t" || rc=$?
            fi
            ;;
        *)
            /usr/bin/stat ${follow_opt:+$follow_opt} -c '%u' "$t" || rc=$?
            ;;
    esac
done
exit "$rc"
""",
    "df": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call df "$@"
avail="$(/usr/bin/jq -r '.df_avail_kb // 104857600' "$MOCK_MACOS_CONFIG")"
total=244140625
used=$((total - avail))
if (( used < 0 )); then
    used=0
fi
printf 'Filesystem   1024-blocks      Used Available '
printf 'Capacity iused     ifree %%iused  Mounted on\\n'
printf '/dev/disk3s5 %11d %9d %9d ' "$total" "$used" "$avail"
printf '   43%%  500000 10000000    5%%   /System/Volumes/Data\\n'
""",
    "mount": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call mount "$@"
check_fail_cmd mount || exit $?
/usr/bin/jq -r '.mounts[]? // empty' "$MOCK_MACOS_CONFIG"
""",
    "tmutil": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call tmutil "$@"
check_fail_cmd tmutil || exit $?
case "${1:-}" in
    listlocalsnapshotdates)
        printf 'Snapshots for disk %s:\\n' "${2:-/}"
        /usr/bin/jq -r '.snapshots[]? // empty' "$MOCK_MACOS_CONFIG"
        ;;
    thinlocalsnapshots)
        printf 'Thinned local snapshots:\\n'
        /usr/bin/jq -r '.snapshots[]? // empty' "$MOCK_MACOS_CONFIG"
        ;;
    status)
        printf 'Backup session status:\\n{\\n'
        printf '    ClientID = "com.apple.backupd";\\n'
        if cfg_bool '.tm_running'; then
            printf '    Running = 1;\\n'
        else
            printf '    Running = 0;\\n'
        fi
        printf '}\\n'
        ;;
    *)
        exit 0
        ;;
esac
""",
    "ps": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call ps "$@"
/usr/bin/jq -r '.processes[]? // empty' "$MOCK_MACOS_CONFIG"
""",
    "lsof": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call lsof "$@"
targets=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        +D|-D)
            shift
            if [[ $# -gt 0 ]]; then
                targets+=("$1")
                shift
            fi
            ;;
        --)
            shift
            while [[ $# -gt 0 ]]; do
                targets+=("$1")
                shift
            done
            ;;
        -F*|-*)
            shift
            ;;
        *)
            targets+=("$1")
            shift
            ;;
    esac
done

open_lines=()
while IFS= read -r line; do
    [[ -n "$line" ]] && open_lines+=("$line")
done < <(/usr/bin/jq -r '.open_paths[]? // empty' "$MOCK_MACOS_CONFIG")

if [[ ${#open_lines[@]} -eq 0 || ${#targets[@]} -eq 0 ]]; then
    exit 1
fi

matched=0
root_prefix="${RMM_TEST_ROOT:-}"
root_prefix="${root_prefix%/}"
for open_p in "${open_lines[@]}"; do
    raw_p="${open_p%/}"
    if [[ -n "$root_prefix" && "$raw_p" != "$root_prefix"/* ]]; then
        mapped_p="${root_prefix}${raw_p}"
    else
        mapped_p="$raw_p"
    fi
    for tgt in "${targets[@]}"; do
        tgt="${tgt%/}"
        if [[ "$raw_p" == "$tgt" || "$raw_p" == "$tgt"/* || \\
              "$mapped_p" == "$tgt" || "$mapped_p" == "$tgt"/* || \\
              "$tgt" == "$mapped_p"/* ]]; then
            if [[ "$matched" -eq 0 ]]; then
                printf 'COMMAND  PID  USER   FD   TYPE DEVICE SIZE/OFF NODE NAME\\n'
            fi
            printf 'App     1234 alice   5u   REG    1,5     4096   99 %s\\n' "$mapped_p"
            matched=1
        fi
    done
done

if [[ "$matched" -eq 1 ]]; then
    exit 0
fi
exit 1
""",
    "dscacheutil": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call dscacheutil "$@"
check_fail_cmd dscacheutil || exit $?
exit 0
""",
    "killall": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call killall "$@"
check_fail_cmd killall || exit $?
exit 0
""",
    "qlmanage": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call qlmanage "$@"
check_fail_cmd qlmanage || exit $?
exit 0
""",
    "atsutil": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call atsutil "$@"
check_fail_cmd atsutil || exit $?
exit 0
""",
    "mdutil": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call mdutil "$@"
check_fail_cmd mdutil || exit $?
status_msg="$(cfg_val '.spotlight_status')"
printf '%s: %s\\n' "${2:-/}" "${status_msg:-Indexing enabled.}"
""",
    "pmset": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call pmset "$@"
if ! cfg_bool '.battery_present'; then
    printf "Now drawing from 'AC Power'\\n"
elif cfg_bool '.ac_power'; then
    printf "Now drawing from 'AC Power'\\n"
    printf " -InternalBattery-0 (id=1234)\\t98%%; charged; 0:00 remaining present: true\\n"
else
    printf "Now drawing from 'Battery Power'\\n"
    printf " -InternalBattery-0 (id=1234)\\t54%%; discharging; 3:12 remaining present: true\\n"
fi
""",
    "ifconfig": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call ifconfig "$@"
cat <<'EOF'
lo0: flags=8049<UP,LOOPBACK,RUNNING,MULTICAST> mtu 16384
\tinet 127.0.0.1 netmask 0xff000000
en0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
\tinet 192.168.1.50 netmask 0xffffff00 broadcast 192.168.1.255
EOF
if cfg_bool '.vpn_active'; then
    cat <<'EOF'
utun3: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1380
\tinet 10.8.0.42 --> 10.8.0.1 netmask 0xffffffff
EOF
else
    cat <<'EOF'
utun0: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1380
EOF
fi
""",
    "diskutil": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call diskutil "$@"
check_fail_cmd diskutil || exit $?
printf 'Finished file system verification on %s\\n' "${2:-/}"
""",
    "plutil": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call plutil "$@"
check_fail_cmd plutil || exit $?
if [[ " $* " == *" -extract "* ]]; then
    exit 1
fi
target="${!#}"
root_prefix="${RMM_TEST_ROOT:-}"
root_prefix="${root_prefix%/}"
logical="$target"
if [[ -n "$root_prefix" && "$logical" == "$root_prefix"* ]]; then
    logical="${logical#$root_prefix}"
fi
while IFS= read -r bad; do
    [[ -z "$bad" ]] && continue
    if [[ "$target" == "$bad" || "$logical" == "$bad" ]]; then
        printf '%s: Unexpected character at line 1\\n' "$target" >&2
        exit 1
    fi
done < <(/usr/bin/jq -r '.plutil_fail_paths[]? // empty' "$MOCK_MACOS_CONFIG")
printf '%s: OK\\n' "$target"
""",
    "brew": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call brew "$@"
check_fail_cmd brew || exit $?
exit 0
""",
    "xcrun": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call xcrun "$@"
check_fail_cmd xcrun || exit $?
exit 0
""",
    "docker": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call docker "$@"
if [[ "${1:-}" == "info" ]]; then
    if cfg_bool '.docker_running'; then
        exit 0
    fi
    exit 1
fi
check_fail_cmd docker || exit $?
exit 0
""",
    "npm": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call npm "$@"
check_fail_cmd npm || exit $?
exit 0
""",
    "pip": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call pip "$@"
check_fail_cmd pip || exit $?
exit 0
""",
    "pip3": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call pip3 "$@"
check_fail_cmd pip3 || exit $?
exit 0
""",
    "purge": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call purge "$@"
check_fail_cmd purge || exit $?
exit 0
""",
    "sudo": """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call sudo "$@"
while [[ $# -gt 0 ]]; do
    case "$1" in
        -n|-H|-E|-k|-K|-v|-b|-i|-s)
            shift
            ;;
        -u|-g|-p|-C)
            shift 2
            ;;
        --)
            shift
            break
            ;;
        -*)
            shift
            ;;
        *)
            break
            ;;
    esac
done
if [[ $# -eq 0 ]]; then
    exit 1
fi
"$@"
""",
}

_PERIODIC_SHIM = """#!/bin/bash
source "${0%/*}/_shim_lib.sh"
log_mock_call periodic "$@"
check_fail_cmd periodic || exit $?
exit 0
"""

_LSREGISTER_SHIM = """#!/bin/bash
if [[ -n "${MOCK_MACOS_CALLS_LOG:-}" ]]; then
    if [[ $# -gt 0 ]]; then
        printf 'lsregister %s\\n' "$*" >> "$MOCK_MACOS_CALLS_LOG"
    else
        printf 'lsregister\\n' >> "$MOCK_MACOS_CALLS_LOG"
    fi
fi
for arg in "$@"; do
    if [[ "$arg" == "-kill" ]]; then
        printf 'lsregister: -kill option is no longer supported on macOS 26+\\n' >&2
        exit 64
    fi
done
exit 0
"""

_BREW_ROOT_SHIM = """#!/bin/bash
if [[ -n "${MOCK_MACOS_CALLS_LOG:-}" ]]; then
    if [[ $# -gt 0 ]]; then
        printf 'brew %s\\n' "$*" >> "$MOCK_MACOS_CALLS_LOG"
    else
        printf 'brew\\n' >> "$MOCK_MACOS_CALLS_LOG"
    fi
fi
exit 0
"""


class MockMacOS:
    """Hermetic mock-macOS filesystem, shim PATH, and scenario driver."""

    def __init__(self, tmp_path: Path, bundled_script: Path) -> None:
        self.base_dir = tmp_path
        self.root = tmp_path / "root"
        self.bin_dir = tmp_path / "bin"
        self.config_path = tmp_path / "mock_macos_config.json"
        self.calls_log = tmp_path / "calls.log"
        self.bundled_script = bundled_script

        self.root.mkdir(parents=True, exist_ok=True)
        self.root.chmod(0o755)
        self.bin_dir.mkdir(parents=True, exist_ok=True)
        self.calls_log.write_text("", encoding="utf-8")

        for rel in _STANDARD_MACOS_DIRS:
            d = self.root / rel
            d.mkdir(parents=True, exist_ok=True)
            d.chmod(0o755)

        (self.root / "dev" / "console").write_text("", encoding="utf-8")

        self._config: dict[str, Any] = {
            "product_version": "26.1",
            "build_version": "25B78",
            "uname_m": "arm64",
            "proc_translated": "0",
            "console_user": "alice",
            "users": {},
            "df_avail_kb": 104857600,
            "mounts": [
                "/dev/disk3s1s1 on / (apfs, sealed, local, read-only, journaled)",
                "/dev/disk3s5 on /System/Volumes/Data (apfs, local, journaled, nobrowse)",
            ],
            "snapshots": [],
            "tm_running": False,
            "processes": [],
            "open_paths": [],
            "vpn_active": False,
            "ac_power": True,
            "battery_present": False,
            "homebrew_prefix": "/opt/homebrew",
            "docker_running": False,
            "spotlight_status": "Indexing enabled.",
            "plutil_fail_paths": [],
            "fail_cmds": {},
        }

        self._install_shims()
        self.set_fda(True)
        self.set_tahoe_arm64()

    def _install_shims(self) -> None:
        lib_path = self.bin_dir / "_shim_lib.sh"
        lib_path.write_text(_SHIM_LIB, encoding="utf-8")
        lib_path.chmod(0o644)

        for name, body in _SHIM_SCRIPTS.items():
            shim = self.bin_dir / name
            shim.write_text(body, encoding="utf-8")
            shim.chmod(0o755)

        lsreg = (
            self.root
            / "System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/"
            "LaunchServices.framework/Versions/A/Support/lsregister"
        )
        lsreg.parent.mkdir(parents=True, exist_ok=True)
        lsreg.write_text(_LSREGISTER_SHIM, encoding="utf-8")
        lsreg.chmod(0o755)

    def _save_config(self) -> None:
        self.config_path.write_text(json.dumps(self._config, indent=2), encoding="utf-8")

    def configure(self, **updates: Any) -> MockMacOS:
        """Update JSON scenario configuration keys and persist."""
        self._config.update(updates)
        self._save_config()
        return self

    def set_periodic_present(self, present: bool) -> None:
        """Install or remove the legacy `periodic` shim on mock PATH."""
        periodic_path = self.bin_dir / "periodic"
        if present:
            periodic_path.write_text(_PERIODIC_SHIM, encoding="utf-8")
            periodic_path.chmod(0o755)
        elif periodic_path.exists():
            periodic_path.unlink()

    def set_homebrew_prefix(self, prefix: str | None) -> None:
        """Place mock `brew` binary at `/opt/homebrew` or `/usr/local` inside mock root."""
        arm_brew = self.root / "opt/homebrew/bin/brew"
        intel_brew = self.root / "usr/local/bin/brew"
        for p in (arm_brew, intel_brew):
            if p.exists():
                p.unlink()

        if prefix == "/opt/homebrew":
            arm_brew.parent.mkdir(parents=True, exist_ok=True)
            arm_brew.write_text(_BREW_ROOT_SHIM, encoding="utf-8")
            arm_brew.chmod(0o755)
        elif prefix == "/usr/local":
            intel_brew.parent.mkdir(parents=True, exist_ok=True)
            intel_brew.write_text(_BREW_ROOT_SHIM, encoding="utf-8")
            intel_brew.chmod(0o755)
        self.configure(homebrew_prefix=prefix or "")

    def set_tahoe_arm64(self) -> MockMacOS:
        """Configure scenario as macOS 26 Tahoe on native Apple Silicon (no `periodic`)."""
        self.set_periodic_present(False)
        self.set_homebrew_prefix("/opt/homebrew")
        return self.configure(
            product_version="26.1",
            build_version="25B78",
            uname_m="arm64",
            proc_translated="0",
        )

    def set_tahoe_rosetta(self) -> MockMacOS:
        """Configure scenario as macOS 26 Tahoe ARM64 running under Rosetta 2 translation."""
        self.set_periodic_present(False)
        self.set_homebrew_prefix("/opt/homebrew")
        return self.configure(
            product_version="26.1",
            build_version="25B78",
            uname_m="x86_64",
            proc_translated="1",
        )

    def set_big_sur_intel(self) -> MockMacOS:
        """Configure scenario as macOS 11 Big Sur Intel x86_64 (`periodic` present)."""
        self.set_periodic_present(True)
        self.set_homebrew_prefix("/usr/local")
        return self.configure(
            product_version="11.7.10",
            build_version="20G1427",
            uname_m="x86_64",
            proc_translated=None,
        )

    def set_fda(self, granted: bool) -> MockMacOS:
        """Control Full Disk Access status via `TCC.db` readability."""
        tcc_db = self.root / "Library/Application Support/com.apple.TCC/TCC.db"
        tcc_db.parent.mkdir(parents=True, exist_ok=True)
        if tcc_db.exists():
            tcc_db.chmod(0o644)
        tcc_db.write_text("SQLite format 3\n", encoding="utf-8")
        tcc_db.chmod(0o644 if granted else 0o000)
        return self

    def path(self, logical_path: str) -> Path:
        """Translate a logical macOS absolute path into `self.root`."""
        rel = logical_path.lstrip("/")
        return self.root / rel if rel else self.root

    def make_file(
        self,
        rel_path: str,
        content: str = "data",
        *,
        size_bytes: int | None = None,
        mode: int = 0o644,
    ) -> Path:
        """Create a file inside `self.root`, creating parent directories with mode 0755."""
        target = self.path(rel_path)
        for parent in reversed(target.relative_to(self.root).parents):
            if str(parent) != ".":
                d = self.root / parent
                d.mkdir(parents=True, exist_ok=True)
                d.chmod(0o755)
        if size_bytes is not None:
            target.write_bytes(b"x" * size_bytes)
        else:
            target.write_text(content, encoding="utf-8")
        target.chmod(mode)
        return target

    def make_old_file(
        self,
        rel_path: str,
        days_old: int = 30,
        *,
        minutes_old: int | None = None,
        content: str = "old-data",
        mode: int = 0o644,
    ) -> Path:
        """Create a file backdated by `days_old` (or `minutes_old`)."""
        target = self.make_file(rel_path, content=content, mode=mode)
        now = os.stat(target).st_mtime
        delta = minutes_old * 60 if minutes_old is not None else days_old * 86400
        old_ts = now - delta
        os.utime(target, (old_ts, old_ts))
        return target

    def make_user(
        self,
        username: str,
        uid: int = 501,
        home_files: dict[str, Any] | Sequence[str] | None = None,
        *,
        set_console: bool = False,
    ) -> Path:
        """Create a local macOS user home directory and register in `dscl` config."""
        home_logical = f"/Users/{username}"
        home_dir = self.path(home_logical)
        home_dir.mkdir(parents=True, exist_ok=True)
        home_dir.chmod(0o755)
        for subdir in (
            "Library/Caches",
            "Library/Logs/DiagnosticReports",
            "Library/Saved Application State",
            "Library/Containers",
            "Library/Group Containers",
            "Library/Mail/V10/MailData",
            "Library/LaunchAgents",
            "Downloads",
            ".Trash",
        ):
            d = home_dir / subdir
            d.mkdir(parents=True, exist_ok=True)
            d.chmod(0o755)

        if isinstance(home_files, dict):
            for rel, spec in home_files.items():
                rel_clean = rel.lstrip("/")
                full_rel = f"{home_logical}/{rel_clean}"
                if isinstance(spec, dict):
                    days_old = spec.get("days_old")
                    minutes_old = spec.get("minutes_old")
                    content = spec.get("content", "data")
                    mode = spec.get("mode", 0o644)
                    if days_old is not None or minutes_old is not None:
                        self.make_old_file(
                            full_rel,
                            days_old=int(days_old or 0),
                            minutes_old=minutes_old,
                            content=content,
                            mode=mode,
                        )
                    else:
                        self.make_file(full_rel, content=content, mode=mode)
                elif isinstance(spec, tuple):
                    content, days_old = spec
                    self.make_old_file(full_rel, days_old=int(days_old), content=str(content))
                else:
                    self.make_file(full_rel, content=str(spec))
        elif home_files is not None:
            for rel in home_files:
                self.make_file(f"{home_logical}/{rel.lstrip('/')}")

        users = dict(self._config.get("users", {}))
        users[username] = {"uid": uid, "home": home_logical}
        updates: dict[str, Any] = {"users": users}
        if set_console or not self._config.get("console_user"):
            updates["console_user"] = username
        self.configure(**updates)
        return home_dir

    def write_values_xml(
        self,
        content: str | None = None,
        *,
        guid: str = "guid",
        entries: dict[str, str] | None = None,
    ) -> Path:
        """Create Datto RMM Mono registry `values.xml` inside mock root."""
        xml_path = self.path(f"/var/root/.mono/registry/{guid}/values.xml")
        xml_path.parent.mkdir(parents=True, exist_ok=True)
        if content is not None:
            xml_path.write_text(content, encoding="utf-8")
            return xml_path

        items = entries if entries is not None else {"Custom2": "baseline-value"}
        lines = ['<?xml version="1.0" encoding="utf-8"?>', "<values>"]
        for key, val in items.items():
            lines.append(f'  <value name="{key}" type="string">{val}</value>')
        lines.append("</values>")
        xml_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
        return xml_path

    def clear_calls(self) -> None:
        """Truncate `calls.log` before a run."""
        self.calls_log.write_text("", encoding="utf-8")

    def read_calls(self) -> list[str]:
        """Return all recorded shim invocations from `calls.log`."""
        if not self.calls_log.is_file():
            return []
        return [
            line
            for line in self.calls_log.read_text(encoding="utf-8").splitlines()
            if line.strip()
        ]

    def build_env(self, extra_env: dict[str, str | None] | None = None) -> dict[str, str]:
        """Construct clean environment variables for invoking the maintenance script."""
        base_path = os.environ.get("PATH", "/usr/bin:/bin")
        env: dict[str, str] = {
            "PATH": f"{self.bin_dir}:{base_path}",
            "HOME": str(self.root / "var" / "root"),
            "LANG": "C",
            "LC_ALL": "C",
            "RMM_TEST_MODE": "1",
            "RMM_TEST_ROOT": str(self.root),
            "RMM_TEST_MOCK_EUID": "0",
            "MOCK_MACOS_CONFIG": str(self.config_path),
            "MOCK_MACOS_CALLS_LOG": str(self.calls_log),
        }
        if extra_env:
            for key, val in extra_env.items():
                if val is None:
                    env.pop(key, None)
                else:
                    env[key] = val
        return env

    def run_maintenance(
        self,
        env: dict[str, str | None] | None = None,
        args: Sequence[str] | None = None,
        *,
        use_dist: bool = False,
        clear_calls: bool = False,
    ) -> subprocess.CompletedProcess[str]:
        """Execute the bundled maintenance script under `/bin/bash` in `RMM_TEST_MODE=1`."""
        if clear_calls:
            self.clear_calls()
        script = (
            PROJECT_DIR / "dist" / BUNDLE_FILENAME if use_dist else self.bundled_script
        )
        run_env = self.build_env(env)
        cmd = ["/bin/bash", str(script), *(args or [])]
        return subprocess.run(
            cmd,
            env=run_env,
            cwd=str(self.root),
            capture_output=True,
            text=True,
            timeout=30,
            check=False,
        )

    def run_bash_snippet(
        self,
        snippet: str,
        *,
        env: dict[str, str | None] | None = None,
    ) -> subprocess.CompletedProcess[str]:
        """Source the bundled script with `RMM_SOURCE_ONLY=1` and execute `snippet`."""
        run_env = self.build_env({"RMM_SOURCE_ONLY": "1", **(env or {})})
        wrapped = f'source {shlex.quote(str(self.bundled_script))}\n{snippet}\n'
        return subprocess.run(
            ["/bin/bash", "-c", wrapped],
            env=run_env,
            cwd=str(self.root),
            capture_output=True,
            text=True,
            timeout=30,
            check=False,
        )


@pytest.fixture(scope="session")
def bundled_script(tmp_path_factory: pytest.TempPathFactory) -> Path:
    """Render the current `src/shell/*.sh` modules into a session-scoped executable bundle."""
    modules = discover_modules(PROJECT_DIR)
    rendered, _ = render_bundle(modules)
    out_dir = tmp_path_factory.mktemp("rmm_bundle")
    bundle_path = out_dir / BUNDLE_FILENAME
    bundle_path.write_text(rendered, encoding="utf-8")
    bundle_path.chmod(0o755)
    return bundle_path


@pytest.fixture()
def mock_macos(tmp_path: Path, bundled_script: Path) -> MockMacOS:
    """Provide a fresh hermetic `MockMacOS` harness per test."""
    return MockMacOS(tmp_path, bundled_script)
