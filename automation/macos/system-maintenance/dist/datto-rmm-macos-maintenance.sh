#!/bin/bash
# Build Version: 1.0.0
# Source SHA-256: 2e4b1800e36e484261a5ea0ca674008da273626f3f745fdd430aeab0d8ac4d3b
# Upstream Base: tw93/Mole @ bc64b137bc0df71345d4cb058eaf3f0105686d14
# === MODULE: 00_header_config.sh ===
# ============================================================================
# Datto RMM macOS Maintenance & Cleanup Script (datto-rmm-macos-maintenance.sh)
# License: GNU General Public License v3.0 or later (GPL-3.0-or-later)
#
# Attribution & Provenance (GPLv3 Section 5(a) Notice):
#   Adapted from tw93/Mole (https://github.com/tw93/Mole),
#   upstream commit bc64b137bc0df71345d4cb058eaf3f0105686d14 (GPLv3).
#   Modified in 2026 for headless non-interactive Datto RMM execution across
#   multi-user macOS endpoints (macOS 11 Big Sur through macOS 26 Tahoe on
#   Apple Silicon ARM64 and Intel x86_64), strict /bin/bash 3.2.57 compliance,
#   Datto RMM UDF/log reporting, and enterprise MDM/EDR/RMM protection.
#
# Additional MIT / Apache-2.0 Patterns Acknowledged:
#   - momenbasel/PureMac (MIT): symlink-resolved ancestor/descendant exclusions
#   - morajabi/poo (MIT): enterprise MDM/EDR/RMM & Apple cache exclusions
#   - guhcostan/mac-cleaner-cli (MIT): DNS/purgeable/Time Machine patterns
#   - mac-cleanup/mac-cleanup-py (Apache-2.0): target catalog conventions
#   - 2ykwang/mac-cleanup-go (MIT): app/developer cleanup path patterns
#   - yakupbulbul/Vervain (MIT): static maintenance command catalog design
# ============================================================================

set -uo pipefail

export BASH_SILENCE_DEPRECATION_WARNING=1
export LC_ALL=C

if [[ "${RMM_TEST_MODE:-0}" != "1" ]]; then
    export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:/opt/homebrew/bin"
fi

umask 022

RMM_SCRIPT_VERSION="1.0.0"
RMM_UPSTREAM_COMMIT="bc64b137bc0df71345d4cb058eaf3f0105686d14"

if [[ -z "${_RMM_00_LOADED:-}" ]]; then
    _RMM_00_LOADED=1
    CFG_PROFILE="conservative"
    CFG_PROFILE_LABEL="Conservative"
    CFG_DRY_RUN="0"
    CFG_TARGET_USERS="ALL"
    CFG_MIN_AGE_DAYS="7"
    CFG_CLEAN_TRASH_DAYS="0"
    CFG_SNAPSHOT_TARGET_GB="10"
    CFG_SKIP_DNS_ON_VPN="1"
    CFG_RESET_FONT_CACHE="0"
    CFG_VERIFY_DISK_VOLUME="0"
    CFG_PURGE_MEMORY="0"
    CFG_CLEAN_MACOS_INSTALLERS="0"
    CFG_WRITE_LOCAL_LOG="1"
    CFG_FAIL_ON_WARNING="0"
    CFG_MAX_RUNTIME_SEC="900"
    CFG_UDF_SLOT=""
    CFG_UDF_SLOT1_WARNING="0"
    CUSTOM_EXCLUSION_PATTERNS=()

    CFG_RAW_CLEAN_SYSTEM_CACHES="profile"
    CFG_RAW_CLEAN_BROWSER_CACHES="profile"
    CFG_RAW_CLEAN_APP_CACHES="profile"
    CFG_RAW_CLEAN_DEV_CACHES="profile"
    CFG_RAW_THIN_SNAPSHOTS="profile"
    CFG_RAW_FLUSH_DNS="profile"
    CFG_RAW_REBUILD_CACHES_LS="profile"

    CFG_CLEAN_SYSTEM_CACHES="1"
    CFG_CLEAN_SYSTEM_CACHE_AGE_DAYS="14"
    CFG_CLEAN_BROWSER_CACHES="0"
    CFG_CLEAN_APP_CACHES="0"
    CFG_CLEAN_DEV_CACHES="0"
    CFG_CLEAN_DEV_SAFE_SUBSET="0"
    CFG_THIN_SNAPSHOTS="0"
    CFG_FLUSH_DNS="1"
    CFG_REBUILD_CACHES_LS="1"
    CFG_CLEAN_SAVED_STATE="0"
    CFG_CLEAN_INCOMPLETE_DOWNLOADS="0"
    CFG_CLEAN_CONTAINERS="0"
    CFG_CLEAN_MAIL_DOWNLOADS="0"
    CFG_CLEAN_ROSETTA_BUNDLE="0"
fi

to_lower() {
    printf '%s' "${1:-}" | LC_ALL=C tr '[:upper:]' '[:lower:]'
}

_rmm_trim_ws() {
    local val="${1:-}"
    val="${val#"${val%%[![:space:]]*}"}"
    val="${val%"${val##*[![:space:]]}"}"
    printf '%s' "$val"
}

parse_bool() {
    local raw="${1:-}"
    local default_val="${2:-false}"
    local trimmed=""
    trimmed=$(_rmm_trim_ws "$raw")
    if [[ -z "$trimmed" ]]; then
        trimmed=$(_rmm_trim_ws "$default_val")
    fi

    local lower=""
    lower=$(to_lower "$trimmed")
    case "$lower" in
        1 | true | yes | y | on)
            printf '1\n'
            return 0
            ;;
        0 | false | no | n | off)
            printf '0\n'
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

_rmm_parse_tristate() {
    local raw="${1:-}"
    local var_name="${2:-}"
    local trimmed=""
    trimmed=$(_rmm_trim_ws "$raw")
    if [[ -z "$trimmed" ]]; then
        printf 'profile\n'
        return 0
    fi

    local lower=""
    lower=$(to_lower "$trimmed")
    case "$lower" in
        profile)
            printf 'profile\n'
            return 0
            ;;
        1 | true | yes | on)
            printf 'true\n'
            return 0
            ;;
        0 | false | no | off)
            printf 'false\n'
            return 0
            ;;
        *)
            printf '[ERROR] [CONFIG] Invalid value for %s: "%s" (expected profile, true, or false)\n' \
                "$var_name" "$raw" >&2
            return 1
            ;;
    esac
}

_rmm_print_help() {
    cat <<EOF
Datto RMM macOS Maintenance & Cleanup Script v${RMM_SCRIPT_VERSION}
Upstream Base: tw93/Mole @ ${RMM_UPSTREAM_COMMIT}

Usage:
  datto-rmm-macos-maintenance.sh [OPTIONS]

CLI Options (override Datto RMM environment variables):
  --profile <PROFILE>   AuditOnly | Conservative | Standard | Deep | Developer
  --dry-run             Report planned actions without deleting or mutating files
  --users <SPEC>        ALL | CONSOLE | NONE | comma-separated usernames
  --min-age <DAYS>      Minimum file age in days (integer >= 0)
  --udf-slot <SLOT>     Datto RMM UDF slot 2..300 (slot 1 is reserved)
  --fail-on-warning     Exit with code 2 when non-fatal warnings occur
  --no-local-log        Disable writing local log under /Library/Logs/DattoRMM-MacMaintenance
  -h, --help            Show this help message and exit 0
  -V, --version         Show version information and exit 0

Datto RMM Input Environment Variables:
  maintenanceProfile, dryRun, targetUsers, minAgeDays,
  cleanSystemCaches, cleanBrowserCaches, cleanAppCaches, cleanDevCaches,
  cleanTrashDays, thinLocalSnapshots, snapshotTargetGB, flushDnsCache,
  skipDnsOnVpn, rebuildCachesAndLs, resetFontCache, verifyDiskVolume,
  purgeMemory, cleanMacOsInstallers, customExclusions, maxRuntimeSec,
  udfSlot, writeLocalLog, failOnWarning
EOF
}

_rmm_apply_tristate() {
    local override="$1"
    local profile_default="$2"
    case "$override" in
        true) printf '1\n' ;;
        false) printf '0\n' ;;
        *) printf '%s\n' "$profile_default" ;;
    esac
}

resolve_profile_config() {
    local prof=""
    prof=$(to_lower "${CFG_PROFILE:-conservative}")
    case "$prof" in
        auditonly)
            CFG_PROFILE="auditonly"
            CFG_PROFILE_LABEL="AuditOnly"
            CFG_DRY_RUN="1"
            CFG_CLEAN_SYSTEM_CACHE_AGE_DAYS="7"
            CFG_CLEAN_SYSTEM_CACHES=$(_rmm_apply_tristate "${CFG_RAW_CLEAN_SYSTEM_CACHES:-profile}" "1")
            CFG_CLEAN_BROWSER_CACHES=$(_rmm_apply_tristate "${CFG_RAW_CLEAN_BROWSER_CACHES:-profile}" "1")
            CFG_CLEAN_APP_CACHES=$(_rmm_apply_tristate "${CFG_RAW_CLEAN_APP_CACHES:-profile}" "1")
            CFG_CLEAN_DEV_CACHES=$(_rmm_apply_tristate "${CFG_RAW_CLEAN_DEV_CACHES:-profile}" "1")
            CFG_CLEAN_DEV_SAFE_SUBSET="0"
            CFG_THIN_SNAPSHOTS=$(_rmm_apply_tristate "${CFG_RAW_THIN_SNAPSHOTS:-profile}" "0")
            CFG_FLUSH_DNS=$(_rmm_apply_tristate "${CFG_RAW_FLUSH_DNS:-profile}" "0")
            CFG_REBUILD_CACHES_LS=$(_rmm_apply_tristate "${CFG_RAW_REBUILD_CACHES_LS:-profile}" "0")
            CFG_CLEAN_SAVED_STATE="1"
            CFG_CLEAN_INCOMPLETE_DOWNLOADS="1"
            CFG_CLEAN_CONTAINERS="1"
            CFG_CLEAN_MAIL_DOWNLOADS="1"
            CFG_CLEAN_ROSETTA_BUNDLE="0"
            ;;
        conservative)
            CFG_PROFILE="conservative"
            CFG_PROFILE_LABEL="Conservative"
            CFG_CLEAN_SYSTEM_CACHE_AGE_DAYS="14"
            CFG_CLEAN_SYSTEM_CACHES=$(_rmm_apply_tristate "${CFG_RAW_CLEAN_SYSTEM_CACHES:-profile}" "1")
            CFG_CLEAN_BROWSER_CACHES=$(_rmm_apply_tristate "${CFG_RAW_CLEAN_BROWSER_CACHES:-profile}" "0")
            CFG_CLEAN_APP_CACHES=$(_rmm_apply_tristate "${CFG_RAW_CLEAN_APP_CACHES:-profile}" "0")
            CFG_CLEAN_DEV_CACHES=$(_rmm_apply_tristate "${CFG_RAW_CLEAN_DEV_CACHES:-profile}" "0")
            CFG_CLEAN_DEV_SAFE_SUBSET="0"
            CFG_THIN_SNAPSHOTS=$(_rmm_apply_tristate "${CFG_RAW_THIN_SNAPSHOTS:-profile}" "0")
            CFG_FLUSH_DNS=$(_rmm_apply_tristate "${CFG_RAW_FLUSH_DNS:-profile}" "1")
            CFG_REBUILD_CACHES_LS=$(_rmm_apply_tristate "${CFG_RAW_REBUILD_CACHES_LS:-profile}" "1")
            CFG_CLEAN_SAVED_STATE="0"
            CFG_CLEAN_INCOMPLETE_DOWNLOADS="0"
            CFG_CLEAN_CONTAINERS="0"
            CFG_CLEAN_MAIL_DOWNLOADS="0"
            CFG_CLEAN_ROSETTA_BUNDLE="0"
            ;;
        standard)
            CFG_PROFILE="standard"
            CFG_PROFILE_LABEL="Standard"
            CFG_CLEAN_SYSTEM_CACHE_AGE_DAYS="7"
            CFG_CLEAN_SYSTEM_CACHES=$(_rmm_apply_tristate "${CFG_RAW_CLEAN_SYSTEM_CACHES:-profile}" "1")
            CFG_CLEAN_BROWSER_CACHES=$(_rmm_apply_tristate "${CFG_RAW_CLEAN_BROWSER_CACHES:-profile}" "1")
            CFG_CLEAN_APP_CACHES=$(_rmm_apply_tristate "${CFG_RAW_CLEAN_APP_CACHES:-profile}" "1")
            CFG_CLEAN_DEV_CACHES=$(_rmm_apply_tristate "${CFG_RAW_CLEAN_DEV_CACHES:-profile}" "0")
            CFG_CLEAN_DEV_SAFE_SUBSET="0"
            CFG_THIN_SNAPSHOTS=$(_rmm_apply_tristate "${CFG_RAW_THIN_SNAPSHOTS:-profile}" "1")
            CFG_FLUSH_DNS=$(_rmm_apply_tristate "${CFG_RAW_FLUSH_DNS:-profile}" "1")
            CFG_REBUILD_CACHES_LS=$(_rmm_apply_tristate "${CFG_RAW_REBUILD_CACHES_LS:-profile}" "1")
            CFG_CLEAN_SAVED_STATE="1"
            CFG_CLEAN_INCOMPLETE_DOWNLOADS="1"
            CFG_CLEAN_CONTAINERS="1"
            CFG_CLEAN_MAIL_DOWNLOADS="0"
            CFG_CLEAN_ROSETTA_BUNDLE="0"
            ;;
        deep)
            CFG_PROFILE="deep"
            CFG_PROFILE_LABEL="Deep"
            CFG_CLEAN_SYSTEM_CACHE_AGE_DAYS="1"
            CFG_CLEAN_SYSTEM_CACHES=$(_rmm_apply_tristate "${CFG_RAW_CLEAN_SYSTEM_CACHES:-profile}" "1")
            CFG_CLEAN_BROWSER_CACHES=$(_rmm_apply_tristate "${CFG_RAW_CLEAN_BROWSER_CACHES:-profile}" "1")
            CFG_CLEAN_APP_CACHES=$(_rmm_apply_tristate "${CFG_RAW_CLEAN_APP_CACHES:-profile}" "1")
            CFG_CLEAN_DEV_CACHES=$(_rmm_apply_tristate "${CFG_RAW_CLEAN_DEV_CACHES:-profile}" "0")
            if [[ "${CFG_RAW_CLEAN_DEV_CACHES:-profile}" == "false" ]]; then
                CFG_CLEAN_DEV_SAFE_SUBSET="0"
            else
                CFG_CLEAN_DEV_SAFE_SUBSET="1"
            fi
            CFG_THIN_SNAPSHOTS=$(_rmm_apply_tristate "${CFG_RAW_THIN_SNAPSHOTS:-profile}" "1")
            CFG_FLUSH_DNS=$(_rmm_apply_tristate "${CFG_RAW_FLUSH_DNS:-profile}" "1")
            CFG_REBUILD_CACHES_LS=$(_rmm_apply_tristate "${CFG_RAW_REBUILD_CACHES_LS:-profile}" "1")
            CFG_CLEAN_SAVED_STATE="1"
            CFG_CLEAN_INCOMPLETE_DOWNLOADS="1"
            CFG_CLEAN_CONTAINERS="1"
            CFG_CLEAN_MAIL_DOWNLOADS="1"
            CFG_CLEAN_ROSETTA_BUNDLE="1"
            ;;
        developer)
            CFG_PROFILE="developer"
            CFG_PROFILE_LABEL="Developer"
            CFG_CLEAN_SYSTEM_CACHE_AGE_DAYS="7"
            CFG_CLEAN_SYSTEM_CACHES=$(_rmm_apply_tristate "${CFG_RAW_CLEAN_SYSTEM_CACHES:-profile}" "1")
            CFG_CLEAN_BROWSER_CACHES=$(_rmm_apply_tristate "${CFG_RAW_CLEAN_BROWSER_CACHES:-profile}" "1")
            CFG_CLEAN_APP_CACHES=$(_rmm_apply_tristate "${CFG_RAW_CLEAN_APP_CACHES:-profile}" "1")
            CFG_CLEAN_DEV_CACHES=$(_rmm_apply_tristate "${CFG_RAW_CLEAN_DEV_CACHES:-profile}" "1")
            CFG_CLEAN_DEV_SAFE_SUBSET="0"
            CFG_THIN_SNAPSHOTS=$(_rmm_apply_tristate "${CFG_RAW_THIN_SNAPSHOTS:-profile}" "1")
            CFG_FLUSH_DNS=$(_rmm_apply_tristate "${CFG_RAW_FLUSH_DNS:-profile}" "1")
            CFG_REBUILD_CACHES_LS=$(_rmm_apply_tristate "${CFG_RAW_REBUILD_CACHES_LS:-profile}" "1")
            CFG_CLEAN_SAVED_STATE="1"
            CFG_CLEAN_INCOMPLETE_DOWNLOADS="1"
            CFG_CLEAN_CONTAINERS="1"
            CFG_CLEAN_MAIL_DOWNLOADS="0"
            CFG_CLEAN_ROSETTA_BUNDLE="1"
            ;;
        *)
            printf '[ERROR] [CONFIG] Invalid maintenanceProfile: "%s" (expected AuditOnly|Conservative|Standard|Deep|Developer)\n' \
                "${CFG_PROFILE:-}" >&2
            exit 1
            ;;
    esac
}

parse_args_and_config() {
    local cli_profile=""
    local cli_dry_run=""
    local cli_users=""
    local cli_min_age=""
    local cli_udf_slot=""
    local cli_udf_slot_set="0"
    local cli_fail_on_warning=""
    local cli_no_local_log="0"

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --help | -h)
                _rmm_print_help
                exit 0
                ;;
            --version | -V)
                printf 'datto-rmm-macos-maintenance.sh %s (upstream tw93/Mole@%s)\n' \
                    "$RMM_SCRIPT_VERSION" "$RMM_UPSTREAM_COMMIT"
                exit 0
                ;;
            --profile)
                shift
                if [[ $# -eq 0 ]]; then
                    printf '[ERROR] [CONFIG] --profile requires an argument\n' >&2
                    exit 1
                fi
                cli_profile="$1"
                ;;
            --profile=*)
                cli_profile="${1#--profile=}"
                ;;
            --dry-run)
                cli_dry_run="true"
                ;;
            --users)
                shift
                if [[ $# -eq 0 ]]; then
                    printf '[ERROR] [CONFIG] --users requires an argument\n' >&2
                    exit 1
                fi
                cli_users="$1"
                ;;
            --users=*)
                cli_users="${1#--users=}"
                ;;
            --min-age)
                shift
                if [[ $# -eq 0 ]]; then
                    printf '[ERROR] [CONFIG] --min-age requires an argument\n' >&2
                    exit 1
                fi
                cli_min_age="$1"
                ;;
            --min-age=*)
                cli_min_age="${1#--min-age=}"
                ;;
            --udf-slot)
                shift
                if [[ $# -eq 0 ]]; then
                    printf '[ERROR] [CONFIG] --udf-slot requires an argument\n' >&2
                    exit 1
                fi
                cli_udf_slot="$1"
                cli_udf_slot_set="1"
                ;;
            --udf-slot=*)
                cli_udf_slot="${1#--udf-slot=}"
                cli_udf_slot_set="1"
                ;;
            --fail-on-warning)
                cli_fail_on_warning="true"
                ;;
            --no-local-log)
                cli_no_local_log="1"
                ;;
            *)
                printf '[ERROR] [CONFIG] Unknown CLI option: %s\n' "$1" >&2
                exit 1
                ;;
        esac
        shift
    done

    # 1. maintenanceProfile
    local raw_profile="${cli_profile:-${maintenanceProfile:-Conservative}}"
    raw_profile=$(_rmm_trim_ws "$raw_profile")
    [[ -n "$raw_profile" ]] || raw_profile="Conservative"
    CFG_PROFILE=$(to_lower "$raw_profile")
    case "$CFG_PROFILE" in
        auditonly | conservative | standard | deep | developer) ;;
        *)
            printf '[ERROR] [CONFIG] Invalid maintenanceProfile: "%s" (expected AuditOnly|Conservative|Standard|Deep|Developer)\n' \
                "$raw_profile" >&2
            exit 1
            ;;
    esac

    # 2. dryRun
    local raw_dry_run="${cli_dry_run:-${dryRun:-false}}"
    CFG_DRY_RUN=$(parse_bool "$raw_dry_run" "false") || {
        printf '[ERROR] [CONFIG] Invalid dryRun value: "%s"\n' "$raw_dry_run" >&2
        exit 1
    }

    # 3. targetUsers
    local raw_users="${cli_users:-${targetUsers:-ALL}}"
    raw_users=$(_rmm_trim_ws "$raw_users")
    [[ -n "$raw_users" ]] || raw_users="ALL"
    CFG_TARGET_USERS="$raw_users"

    # 4. minAgeDays
    local raw_min_age="${cli_min_age:-${minAgeDays:-7}}"
    raw_min_age=$(_rmm_trim_ws "$raw_min_age")
    [[ -n "$raw_min_age" ]] || raw_min_age="7"
    if [[ ! "$raw_min_age" =~ ^[0-9]+$ ]]; then
        printf '[ERROR] [CONFIG] Invalid minAgeDays: "%s" (expected integer >= 0)\n' "$raw_min_age" >&2
        exit 1
    fi
    CFG_MIN_AGE_DAYS=$((10#$raw_min_age))

    # 5-11. Tri-state overrides
    CFG_RAW_CLEAN_SYSTEM_CACHES=$(_rmm_parse_tristate "${cleanSystemCaches:-profile}" "cleanSystemCaches") || exit 1
    CFG_RAW_CLEAN_BROWSER_CACHES=$(_rmm_parse_tristate "${cleanBrowserCaches:-profile}" "cleanBrowserCaches") || exit 1
    CFG_RAW_CLEAN_APP_CACHES=$(_rmm_parse_tristate "${cleanAppCaches:-profile}" "cleanAppCaches") || exit 1
    CFG_RAW_CLEAN_DEV_CACHES=$(_rmm_parse_tristate "${cleanDevCaches:-profile}" "cleanDevCaches") || exit 1
    CFG_RAW_THIN_SNAPSHOTS=$(_rmm_parse_tristate "${thinLocalSnapshots:-profile}" "thinLocalSnapshots") || exit 1
    CFG_RAW_FLUSH_DNS=$(_rmm_parse_tristate "${flushDnsCache:-profile}" "flushDnsCache") || exit 1
    CFG_RAW_REBUILD_CACHES_LS=$(_rmm_parse_tristate "${rebuildCachesAndLs:-profile}" "rebuildCachesAndLs") || exit 1

    # 12. cleanTrashDays
    local raw_trash_days=""
    raw_trash_days=$(_rmm_trim_ws "${cleanTrashDays:-}")
    if [[ -z "$raw_trash_days" ]]; then
        if [[ "$CFG_PROFILE" == "deep" ]]; then
            CFG_CLEAN_TRASH_DAYS="30"
        else
            CFG_CLEAN_TRASH_DAYS="0"
        fi
    else
        if [[ ! "$raw_trash_days" =~ ^[0-9]+$ ]]; then
            printf '[ERROR] [CONFIG] Invalid cleanTrashDays: "%s" (expected integer >= 0)\n' \
                "$raw_trash_days" >&2
            exit 1
        fi
        CFG_CLEAN_TRASH_DAYS=$((10#$raw_trash_days))
    fi

    # 13. snapshotTargetGB
    local raw_snapshot_gb=""
    raw_snapshot_gb=$(_rmm_trim_ws "${snapshotTargetGB:-}")
    if [[ -z "$raw_snapshot_gb" ]]; then
        if [[ "$CFG_PROFILE" == "deep" ]]; then
            CFG_SNAPSHOT_TARGET_GB="25"
        else
            CFG_SNAPSHOT_TARGET_GB="10"
        fi
    else
        if [[ ! "$raw_snapshot_gb" =~ ^[0-9]+$ ]] || [[ $((10#$raw_snapshot_gb)) -lt 1 ]]; then
            printf '[ERROR] [CONFIG] Invalid snapshotTargetGB: "%s" (expected integer >= 1)\n' \
                "$raw_snapshot_gb" >&2
            exit 1
        fi
        CFG_SNAPSHOT_TARGET_GB=$((10#$raw_snapshot_gb))
    fi

    # 14-20. Boolean flags
    CFG_SKIP_DNS_ON_VPN=$(parse_bool "${skipDnsOnVpn:-true}" "true") || {
        printf '[ERROR] [CONFIG] Invalid skipDnsOnVpn: "%s"\n' "${skipDnsOnVpn:-}" >&2
        exit 1
    }
    CFG_RESET_FONT_CACHE=$(parse_bool "${resetFontCache:-false}" "false") || {
        printf '[ERROR] [CONFIG] Invalid resetFontCache: "%s"\n' "${resetFontCache:-}" >&2
        exit 1
    }
    CFG_VERIFY_DISK_VOLUME=$(parse_bool "${verifyDiskVolume:-false}" "false") || {
        printf '[ERROR] [CONFIG] Invalid verifyDiskVolume: "%s"\n' "${verifyDiskVolume:-}" >&2
        exit 1
    }
    CFG_PURGE_MEMORY=$(parse_bool "${purgeMemory:-false}" "false") || {
        printf '[ERROR] [CONFIG] Invalid purgeMemory: "%s"\n' "${purgeMemory:-}" >&2
        exit 1
    }
    CFG_CLEAN_MACOS_INSTALLERS=$(parse_bool "${cleanMacOsInstallers:-false}" "false") || {
        printf '[ERROR] [CONFIG] Invalid cleanMacOsInstallers: "%s"\n' "${cleanMacOsInstallers:-}" >&2
        exit 1
    }

    if [[ "$cli_no_local_log" == "1" ]]; then
        CFG_WRITE_LOCAL_LOG="0"
    else
        CFG_WRITE_LOCAL_LOG=$(parse_bool "${writeLocalLog:-true}" "true") || {
            printf '[ERROR] [CONFIG] Invalid writeLocalLog: "%s"\n' "${writeLocalLog:-}" >&2
            exit 1
        }
    fi

    local raw_fail_warn="${cli_fail_on_warning:-${failOnWarning:-false}}"
    CFG_FAIL_ON_WARNING=$(parse_bool "$raw_fail_warn" "false") || {
        printf '[ERROR] [CONFIG] Invalid failOnWarning: "%s"\n' "$raw_fail_warn" >&2
        exit 1
    }

    # 21. customExclusions
    CUSTOM_EXCLUSION_PATTERNS=()
    local raw_exclusions="${customExclusions:-}"
    if [[ -n "$raw_exclusions" ]]; then
        local normalized_excl=""
        normalized_excl=$(printf '%s\n' "$raw_exclusions" | LC_ALL=C tr '\r,' '\n\n')
        local excl_line=""
        while IFS= read -r excl_line || [[ -n "$excl_line" ]]; do
            excl_line=$(_rmm_trim_ws "$excl_line")
            [[ -n "$excl_line" ]] || continue
            CUSTOM_EXCLUSION_PATTERNS[${#CUSTOM_EXCLUSION_PATTERNS[@]}]="$excl_line"
        done <<< "$normalized_excl"
    fi

    # 22. maxRuntimeSec
    local raw_max_runtime=""
    raw_max_runtime=$(_rmm_trim_ws "${maxRuntimeSec:-900}")
    [[ -n "$raw_max_runtime" ]] || raw_max_runtime="900"
    if [[ ! "$raw_max_runtime" =~ ^[0-9]+$ ]] || [[ $((10#$raw_max_runtime)) -lt 30 ]]; then
        printf '[ERROR] [CONFIG] Invalid maxRuntimeSec: "%s" (expected integer >= 30)\n' \
            "$raw_max_runtime" >&2
        exit 1
    fi
    CFG_MAX_RUNTIME_SEC=$((10#$raw_max_runtime))

    # 23. udfSlot (empty = disabled, 1 = reserved warning, 2..300 = valid)
    local raw_udf=""
    if [[ "$cli_udf_slot_set" == "1" ]]; then
        raw_udf="$cli_udf_slot"
    else
        raw_udf="${udfSlot:-}"
    fi
    raw_udf=$(_rmm_trim_ws "$raw_udf")
    CFG_UDF_SLOT=""
    CFG_UDF_SLOT1_WARNING="0"
    if [[ -n "$raw_udf" ]]; then
        if [[ ! "$raw_udf" =~ ^[0-9]+$ ]]; then
            printf '[ERROR] [CONFIG] Invalid udfSlot: "%s" (expected empty or integer 2..300)\n' \
                "$raw_udf" >&2
            exit 1
        fi
        local slot_num=$((10#$raw_udf))
        if [[ $slot_num -eq 1 ]]; then
            CFG_UDF_SLOT=""
            CFG_UDF_SLOT1_WARNING="1"
        elif [[ $slot_num -ge 2 && $slot_num -le 300 ]]; then
            CFG_UDF_SLOT="$slot_num"
        else
            printf '[ERROR] [CONFIG] Invalid udfSlot: "%s" (must be 2..300; slot 1 is reserved)\n' \
                "$raw_udf" >&2
            exit 1
        fi
    fi

    resolve_profile_config
}

# === MODULE: 10_core_logging_and_env.sh ===
# ============================================================================
# Module: 10_core_logging_and_env.sh
# Purpose: Path mapping (test mode), structured logging, log rotation, locking,
#          runtime budget tracking, environment detection, and telemetry counters.
# ============================================================================

set -uo pipefail

if [[ -z "${_RMM_10_LOADED:-}" ]]; then
    _RMM_10_LOADED=1
    RMM_LOCAL_LOG_DIR="${RMM_LOCAL_LOG_DIR:-}"
    RMM_LOCAL_LOG_FILE="${RMM_LOCAL_LOG_FILE:-}"
    RMM_DEBUG="${RMM_DEBUG:-0}"
    _RMM_LOCK_HELD="0"
    _RMM_LOCK_ACQUIRED_PATH=""

    HOST_OS_VERSION="${HOST_OS_VERSION:-unknown}"
    HOST_OS_MAJOR="${HOST_OS_MAJOR:-0}"
    HOST_OS_BUILD="${HOST_OS_BUILD:-unknown}"
    HOST_NAME="${HOST_NAME:-unknown}"
    HOST_ARCH_UNAME="${HOST_ARCH_UNAME:-unknown}"
    HOST_IS_ROSETTA="${HOST_IS_ROSETTA:-0}"
    HOST_ARCH_HW="${HOST_ARCH_HW:-unknown}"
    HOST_ARCH_DESC="${HOST_ARCH_DESC:-unknown}"

    STAT_TASKS_APPLIED="${STAT_TASKS_APPLIED:-0}"
    STAT_TASKS_UNCHANGED="${STAT_TASKS_UNCHANGED:-0}"
    STAT_TASKS_SKIPPED="${STAT_TASKS_SKIPPED:-0}"
    STAT_TASKS_UNAVAILABLE="${STAT_TASKS_UNAVAILABLE:-0}"
    STAT_TASKS_FAILED="${STAT_TASKS_FAILED:-0}"
    STAT_WARNINGS="${STAT_WARNINGS:-0}"

    RECLAIMED_SYSTEM_KB="${RECLAIMED_SYSTEM_KB:-0}"
    RECLAIMED_USERS_KB="${RECLAIMED_USERS_KB:-0}"
    RECLAIMED_BROWSERS_KB="${RECLAIMED_BROWSERS_KB:-0}"
    RECLAIMED_APPS_KB="${RECLAIMED_APPS_KB:-0}"
    RECLAIMED_DEV_KB="${RECLAIMED_DEV_KB:-0}"
    RECLAIMED_TRASH_KB="${RECLAIMED_TRASH_KB:-0}"
    STAT_ITEMS_REMOVED="${STAT_ITEMS_REMOVED:-0}"

    DISK_FREE_BEFORE_KB="${DISK_FREE_BEFORE_KB:-0}"
    DISK_FREE_AFTER_KB="${DISK_FREE_AFTER_KB:-0}"

    WARNING_MESSAGES=()
fi

rmm_path() {
    local p="${1:-}"
    if [[ "${RMM_TEST_MODE:-0}" == "1" && -n "${RMM_TEST_ROOT:-}" ]]; then
        local root="${RMM_TEST_ROOT%/}"
        [[ -n "$root" ]] || root="/"
        if [[ "$root" != "/" ]]; then
            if [[ "$p" == "$root" || "$p" == "$root/"* ]]; then
                printf '%s\n' "$p"
                return 0
            fi
            if [[ "$p" == "/" ]]; then
                printf '%s\n' "$root"
                return 0
            fi
            if [[ "$p" == /* ]]; then
                printf '%s%s\n' "$root" "$p"
                return 0
            fi
        fi
    fi
    printf '%s\n' "$p"
}

rmm_strip_test_root() {
    local p="${1:-}"
    if [[ "${RMM_TEST_MODE:-0}" == "1" && -n "${RMM_TEST_ROOT:-}" ]]; then
        local root="${RMM_TEST_ROOT%/}"
        if [[ -n "$root" && "$root" != "/" ]]; then
            if [[ "$p" == "$root" ]]; then
                printf '/\n'
                return 0
            elif [[ "$p" == "$root/"* ]]; then
                printf '%s\n' "${p#"$root"}"
                return 0
            fi
        fi
    fi
    printf '%s\n' "$p"
}

rmm_euid() {
    if [[ "${RMM_TEST_MODE:-0}" == "1" && -n "${RMM_TEST_MOCK_EUID:-}" ]]; then
        printf '%s\n' "$RMM_TEST_MOCK_EUID"
        return 0
    fi
    printf '%s\n' "${EUID:-$(id -u)}"
}

_rmm_sanitize_log_text() {
    local text="${1:-}"
    if [[ "$text" == *[[:cntrl:]]* ]]; then
        text=$(printf '%s' "$text" | LC_ALL=C tr '\r\n\t' '   ' | LC_ALL=C tr '\001-\037\177' '?') || text=""
    fi
    printf '%s' "$text"
}

_rmm_write_log_line() {
    local level="$1"
    local section="${2:-GENERAL}"
    local msg="${3:-}"
    local ts=""
    ts=$(date -u '+%Y-%m-%d %H:%M:%S UTC' 2>/dev/null || echo "1970-01-01 00:00:00 UTC")
    local safe_section=""
    local safe_msg=""
    safe_section=$(_rmm_sanitize_log_text "$section")
    safe_msg=$(_rmm_sanitize_log_text "$msg")
    local formatted="[${ts}] [${level}] [${safe_section}] ${safe_msg}"

    case "$level" in
        ERROR | DEBUG)
            printf '%s\n' "$formatted" >&2
            ;;
        *)
            printf '%s\n' "$formatted"
            ;;
    esac

    if [[ "${CFG_WRITE_LOCAL_LOG:-1}" == "1" && -n "${RMM_LOCAL_LOG_FILE:-}" ]]; then
        if [[ ! -L "$RMM_LOCAL_LOG_FILE" ]]; then
            printf '%s\n' "$formatted" >> "$RMM_LOCAL_LOG_FILE" 2>/dev/null || true
        fi
    fi
}

log_info() {
    local section="${1:-GENERAL}"
    local msg="${2:-}"
    if [[ $# -lt 2 ]]; then
        msg="$section"
        section="GENERAL"
    fi
    _rmm_write_log_line "INFO" "$section" "$msg"
}

log_warn() {
    local section="${1:-GENERAL}"
    local msg="${2:-}"
    if [[ $# -lt 2 ]]; then
        msg="$section"
        section="GENERAL"
    fi
    _rmm_write_log_line "WARN" "$section" "$msg"
}

log_error() {
    local section="${1:-GENERAL}"
    local msg="${2:-}"
    if [[ $# -lt 2 ]]; then
        msg="$section"
        section="GENERAL"
    fi
    _rmm_write_log_line "ERROR" "$section" "$msg"
}

log_debug() {
    [[ "${RMM_DEBUG:-0}" == "1" ]] || return 0
    local section="${1:-GENERAL}"
    local msg="${2:-}"
    if [[ $# -lt 2 ]]; then
        msg="$section"
        section="GENERAL"
    fi
    _rmm_write_log_line "DEBUG" "$section" "$msg"
}

rotate_local_logs() {
    local log_dir="${1:-${RMM_LOCAL_LOG_DIR:-$(rmm_path "/Library/Logs/DattoRMM-MacMaintenance")}}"
    [[ -d "$log_dir" && ! -L "$log_dir" ]] || return 0

    local listing=""
    listing=$(cd "$log_dir" 2>/dev/null && ls -1t -- *.log 2>/dev/null || true)
    [[ -n "$listing" ]] || return 0

    local count=0
    local fname=""
    while IFS= read -r fname; do
        [[ -n "$fname" ]] || continue
        local fpath="${log_dir}/${fname}"
        [[ -f "$fpath" && ! -L "$fpath" ]] || continue
        count=$((count + 1))
        if [[ $count -gt 10 ]]; then
            rm -f -- "$fpath" 2>/dev/null || true
        fi
    done <<< "$listing"
    return 0
}

init_local_log() {
    local log_dir="${RMM_LOCAL_LOG_DIR:-$(rmm_path "/Library/Logs/DattoRMM-MacMaintenance")}"
    RMM_LOCAL_LOG_DIR="$log_dir"

    if [[ "${CFG_WRITE_LOCAL_LOG:-1}" != "1" ]]; then
        RMM_LOCAL_LOG_FILE=""
        return 0
    fi

    if [[ -L "$log_dir" ]]; then
        RMM_LOCAL_LOG_FILE=""
        printf '[WARN] [LOG] Refusing symlinked local log directory: %s\n' "$log_dir" >&2
        return 0
    fi

    if ! mkdir -p "$log_dir" 2>/dev/null; then
        RMM_LOCAL_LOG_FILE=""
        return 0
    fi

    local stamp=""
    stamp=$(date -u '+%Y%m%dT%H%M%SZ' 2>/dev/null || echo "00000000T000000Z")
    local candidate="${log_dir}/maintenance-${stamp}-$$.log"
    local seq=0
    while [[ -e "$candidate" || -L "$candidate" ]]; do
        seq=$((seq + 1))
        candidate="${log_dir}/maintenance-${stamp}-$$-${seq}.log"
    done

    if (umask 077 && : > "$candidate") 2>/dev/null; then
        RMM_LOCAL_LOG_FILE="$candidate"
        rotate_local_logs "$log_dir"
    else
        RMM_LOCAL_LOG_FILE=""
    fi
    return 0
}

acquire_lock() {
    local lock_dir="${RMM_LOCK_DIR:-$(rmm_path "/var/run/datto-mac-maint.lock")}"
    local lock_parent=""
    lock_parent=$(dirname "$lock_dir")

    if ! mkdir -p "$lock_parent" 2>/dev/null; then
        log_error "LOCK" "Cannot create lock parent directory: $lock_parent"
        return 1
    fi

    if mkdir "$lock_dir" 2>/dev/null; then
        printf '%s\n' "$$" > "${lock_dir}/pid" 2>/dev/null || true
        _RMM_LOCK_HELD="1"
        _RMM_LOCK_ACQUIRED_PATH="$lock_dir"
        return 0
    fi

    # Lock exists; inspect PID file (briefly wait once in case creator is writing pid)
    local pid_file="${lock_dir}/pid"
    if [[ ! -f "$pid_file" ]]; then
        sleep 1
    fi

    local existing_pid=""
    if [[ -f "$pid_file" && ! -L "$pid_file" ]]; then
        existing_pid=$(head -n 1 "$pid_file" 2>/dev/null || true)
        existing_pid="${existing_pid//[^0-9]/}"
    fi

    if [[ -n "$existing_pid" && "$existing_pid" =~ ^[0-9]+$ ]]; then
        if kill -0 "$existing_pid" 2>/dev/null; then
            log_error "LOCK" "Another maintenance run is already active (PID ${existing_pid}, lock ${lock_dir})"
            return 1
        fi
    fi

    # Stale lock detected
    log_warn "LOCK" "Removing stale lock directory: $lock_dir (previous PID: ${existing_pid:-unknown})"
    rm -rf -- "$lock_dir" 2>/dev/null || true

    if mkdir "$lock_dir" 2>/dev/null; then
        printf '%s\n' "$$" > "${lock_dir}/pid" 2>/dev/null || true
        _RMM_LOCK_HELD="1"
        _RMM_LOCK_ACQUIRED_PATH="$lock_dir"
        return 0
    fi

    log_error "LOCK" "Failed to acquire lock directory: $lock_dir"
    return 1
}

release_lock() {
    if [[ "${_RMM_LOCK_HELD:-0}" != "1" ]]; then
        return 0
    fi
    local lock_dir="${_RMM_LOCK_ACQUIRED_PATH:-${RMM_LOCK_DIR:-$(rmm_path "/var/run/datto-mac-maint.lock")}}"
    if [[ -d "$lock_dir" && ! -L "$lock_dir" ]]; then
        local lock_pid=""
        if [[ -f "${lock_dir}/pid" && ! -L "${lock_dir}/pid" ]]; then
            lock_pid=$(head -n 1 "${lock_dir}/pid" 2>/dev/null || true)
        fi
        if [[ -z "$lock_pid" || "$lock_pid" == "$$" ]]; then
            rm -rf -- "$lock_dir" 2>/dev/null || true
        fi
    fi
    _RMM_LOCK_HELD="0"
    _RMM_LOCK_ACQUIRED_PATH=""
    return 0
}

get_epoch_seconds() {
    local ts=""
    ts=$(date -u +%s 2>/dev/null || echo "")
    if [[ "$ts" =~ ^[0-9]+$ ]]; then
        printf '%s\n' "$ts"
    else
        printf '0\n'
    fi
}

RMM_START_EPOCH="${RMM_START_EPOCH:-$(get_epoch_seconds)}"

budget_remaining_sec() {
    local max_sec="${CFG_MAX_RUNTIME_SEC:-900}"
    [[ "$max_sec" =~ ^[0-9]+$ ]] || max_sec=900
    local start="${RMM_START_EPOCH:-0}"
    [[ "$start" =~ ^[0-9]+$ ]] || start=0
    local now=""
    now=$(get_epoch_seconds)
    local elapsed=$((now - start))
    if [[ $elapsed -lt 0 ]]; then
        elapsed=0
    fi
    local remaining=$((max_sec - elapsed))
    if [[ $remaining -lt 0 ]]; then
        remaining=0
    fi
    printf '%s\n' "$remaining"
}

is_budget_exceeded() {
    local remaining=""
    remaining=$(budget_remaining_sec)
    [[ "$remaining" -le 0 ]]
}

detect_environment() {
    local sw_vers_cmd="sw_vers"
    local sysctl_cmd="sysctl"
    if [[ "${RMM_TEST_MODE:-0}" != "1" ]]; then
        [[ -x /usr/bin/sw_vers ]] && sw_vers_cmd="/usr/bin/sw_vers"
        [[ -x /usr/sbin/sysctl ]] && sysctl_cmd="/usr/sbin/sysctl"
    fi

    HOST_OS_VERSION=$("$sw_vers_cmd" -productVersion 2>/dev/null || echo "unknown")
    HOST_OS_VERSION="${HOST_OS_VERSION//$'\r'/}"
    [[ -n "$HOST_OS_VERSION" ]] || HOST_OS_VERSION="unknown"

    local major_part="${HOST_OS_VERSION%%.*}"
    if [[ "$major_part" =~ ^[0-9]+$ ]]; then
        HOST_OS_MAJOR="$((10#$major_part))"
    else
        HOST_OS_MAJOR="0"
    fi

    HOST_OS_BUILD=$("$sw_vers_cmd" -buildVersion 2>/dev/null || echo "unknown")
    HOST_OS_BUILD="${HOST_OS_BUILD//$'\r'/}"
    [[ -n "$HOST_OS_BUILD" ]] || HOST_OS_BUILD="unknown"

    HOST_NAME=$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo "unknown")
    HOST_NAME="${HOST_NAME//$'\r'/}"
    [[ -n "$HOST_NAME" ]] || HOST_NAME="unknown"

    HOST_ARCH_UNAME=$(uname -m 2>/dev/null || echo "unknown")
    HOST_ARCH_UNAME="${HOST_ARCH_UNAME//$'\r'/}"
    [[ -n "$HOST_ARCH_UNAME" ]] || HOST_ARCH_UNAME="unknown"

    local proc_translated=""
    proc_translated=$("$sysctl_cmd" -n sysctl.proc_translated 2>/dev/null || echo "0")
    proc_translated="${proc_translated//[^0-9]/}"
    if [[ "$proc_translated" == "1" ]]; then
        HOST_IS_ROSETTA="1"
    else
        HOST_IS_ROSETTA="0"
    fi

    if [[ "$HOST_ARCH_UNAME" == "arm64" || "$HOST_IS_ROSETTA" == "1" ]]; then
        HOST_ARCH_HW="arm64"
    else
        HOST_ARCH_HW="$HOST_ARCH_UNAME"
    fi

    if [[ "$HOST_IS_ROSETTA" == "1" ]]; then
        HOST_ARCH_DESC="arm64 (rosetta)"
    elif [[ "$HOST_ARCH_HW" == "arm64" ]]; then
        HOST_ARCH_DESC="arm64 (native)"
    else
        HOST_ARCH_DESC="$HOST_ARCH_UNAME"
    fi
}

get_free_space_kb() {
    local target=""
    local data_vol=""
    data_vol=$(rmm_path "/System/Volumes/Data")
    if [[ -d "$data_vol" ]]; then
        target="$data_vol"
    else
        target=$(rmm_path "/")
    fi

    local df_out=""
    df_out=$(df -k "$target" 2>/dev/null || true)
    if [[ -z "$df_out" ]]; then
        printf '0\n'
        return 0
    fi

    local avail_kb=""
    avail_kb=$(printf '%s\n' "$df_out" | LC_ALL=C awk '
        NR == 2 && NF >= 4 { print $4; exit }
        NR == 3 && NF >= 3 { print $3; exit }
    ' 2>/dev/null || true)

    if [[ "$avail_kb" =~ ^[0-9]+$ ]]; then
        printf '%s\n' "$avail_kb"
    else
        printf '0\n'
    fi
}

get_path_size_kb() {
    local target="${1:-}"
    if [[ -z "$target" ]] || [[ ! -e "$target" && ! -L "$target" ]]; then
        printf '0\n'
        return 0
    fi

    local kb=""
    kb=$(du -sk "$target" 2>/dev/null | LC_ALL=C awk 'NR==1 {print $1}' || true)
    if [[ "$kb" =~ ^[0-9]+$ ]]; then
        printf '%s\n' "$kb"
    else
        printf '0\n'
    fi
}

bytes_to_human_kb() {
    local kb="${1:-0}"
    if [[ ! "$kb" =~ ^[0-9]+$ ]]; then
        printf '0 KB\n'
        return 0
    fi

    if [[ $kb -ge 1048576 ]]; then
        LC_ALL=C awk -v k="$kb" 'BEGIN { printf "%.1f GB\n", k / 1048576 }'
    elif [[ $kb -ge 1024 ]]; then
        LC_ALL=C awk -v k="$kb" 'BEGIN { printf "%.1f MB\n", k / 1024 }'
    else
        printf '%d KB\n' "$kb"
    fi
}

record_task_outcome() {
    local outcome="${1:-FAILED}"
    local section="${2:-GENERAL}"
    local detail="${3:-}"
    local norm_outcome=""
    norm_outcome=$(to_lower "$outcome")

    case "$norm_outcome" in
        applied)
            STAT_TASKS_APPLIED=$((STAT_TASKS_APPLIED + 1))
            log_info "$section" "[APPLIED] $detail"
            ;;
        unchanged)
            STAT_TASKS_UNCHANGED=$((STAT_TASKS_UNCHANGED + 1))
            log_info "$section" "[UNCHANGED] $detail"
            ;;
        skipped)
            STAT_TASKS_SKIPPED=$((STAT_TASKS_SKIPPED + 1))
            log_info "$section" "[SKIPPED] $detail"
            ;;
        unavailable)
            STAT_TASKS_UNAVAILABLE=$((STAT_TASKS_UNAVAILABLE + 1))
            log_info "$section" "[UNAVAILABLE] $detail"
            ;;
        failed | *)
            STAT_TASKS_FAILED=$((STAT_TASKS_FAILED + 1))
            log_error "$section" "[FAILED] $detail"
            ;;
    esac
}

record_reclaimed_kb() {
    local category="${1:-system}"
    local kb="${2:-0}"
    local items="${3:-1}"

    [[ "$kb" =~ ^[0-9]+$ ]] || kb=0
    [[ "$items" =~ ^[0-9]+$ ]] || items=0

    local norm_cat=""
    norm_cat=$(to_lower "$category")
    case "$norm_cat" in
        system) RECLAIMED_SYSTEM_KB=$((RECLAIMED_SYSTEM_KB + kb)) ;;
        users | user) RECLAIMED_USERS_KB=$((RECLAIMED_USERS_KB + kb)) ;;
        browsers | browser) RECLAIMED_BROWSERS_KB=$((RECLAIMED_BROWSERS_KB + kb)) ;;
        apps | app) RECLAIMED_APPS_KB=$((RECLAIMED_APPS_KB + kb)) ;;
        dev) RECLAIMED_DEV_KB=$((RECLAIMED_DEV_KB + kb)) ;;
        trash) RECLAIMED_TRASH_KB=$((RECLAIMED_TRASH_KB + kb)) ;;
        *) RECLAIMED_SYSTEM_KB=$((RECLAIMED_SYSTEM_KB + kb)) ;;
    esac

    STAT_ITEMS_REMOVED=$((STAT_ITEMS_REMOVED + items))
}

record_warning() {
    local section="${1:-GENERAL}"
    local msg="${2:-}"
    if [[ $# -lt 2 ]]; then
        msg="$section"
        section="GENERAL"
    fi
    STAT_WARNINGS=$((STAT_WARNINGS + 1))
    WARNING_MESSAGES[${#WARNING_MESSAGES[@]}]="[${section}] ${msg}"
    log_warn "$section" "$msg"
}

# === MODULE: 20_core_timeout_and_probes.sh ===
# ============================================================================
# Module: 20_core_timeout_and_probes.sh
# Purpose: Bounded command execution (gtimeout/timeout -> Perl setsid -> shell
#          fallback) and host environment/safety probes (FDA, mounts, AC power,
#          VPN, Time Machine, Software Update, lsregister).
# ============================================================================

set -uo pipefail

if [[ -z "${_RMM_20_LOADED:-}" ]]; then
    _RMM_20_LOADED=1
    RMM_TIMEOUT_BIN="${RMM_TIMEOUT_BIN:-}"
    RMM_TIMEOUT_PERL_BIN="${RMM_TIMEOUT_PERL_BIN:-}"
    RMM_TIMEOUT_INITIALIZED="${RMM_TIMEOUT_INITIALIZED:-0}"

    HOST_FDA_STATUS="${HOST_FDA_STATUS:-DENIED}"
    HOST_NETWORK_VOL_MOUNTED="${HOST_NETWORK_VOL_MOUNTED:-1}"
    HOST_VPN_ACTIVE="${HOST_VPN_ACTIVE:-1}"
    HOST_AC_POWER="${HOST_AC_POWER:-0}"
    HOST_TM_RUNNING="${HOST_TM_RUNNING:-1}"
    HOST_SWUPDATE_ACTIVE="${HOST_SWUPDATE_ACTIVE:-1}"
fi

_rmm_timeout_bin_is_compatible() {
    local bin="${1:-}"
    [[ -n "$bin" && -x "$bin" ]] || return 1

    if [[ "$bin" == "/usr/bin/timeout" && "${RMM_TEST_MODE:-0}" != "1" ]]; then
        return 0
    fi

    local version_text=""
    version_text=$("$bin" --version < /dev/null 2>/dev/null || true)
    if [[ "$version_text" == *"GNU coreutils"* ]]; then
        return 0
    fi

    local true_bin=""
    local sleep_bin=""
    true_bin=$(command -v true 2>/dev/null || true)
    sleep_bin=$(command -v sleep 2>/dev/null || true)
    [[ -n "$true_bin" && -n "$sleep_bin" ]] || return 1

    "$bin" -k 2 1 "$true_bin" < /dev/null >/dev/null 2>&1 || return 1
    local probe_rc=0
    "$bin" -k 2 0.1 "$sleep_bin" 2 < /dev/null >/dev/null 2>&1 || probe_rc=$?
    [[ $probe_rc -eq 124 ]]
}

init_timeout_backend() {
    RMM_TIMEOUT_BIN=""
    RMM_TIMEOUT_PERL_BIN=""

    local candidate=""
    local candidate_path=""
    for candidate in gtimeout timeout /usr/bin/timeout; do
        if [[ "$candidate" == /* && "${RMM_TEST_MODE:-0}" == "1" ]]; then
            continue
        fi
        candidate_path=$(command -v "$candidate" 2>/dev/null || true)
        [[ -n "$candidate_path" && -x "$candidate_path" ]] || continue
        if _rmm_timeout_bin_is_compatible "$candidate_path"; then
            RMM_TIMEOUT_BIN="$candidate_path"
            break
        fi
    done

    local perl_candidate=""
    if [[ "${RMM_TEST_MODE:-0}" != "1" && -x /usr/bin/perl ]]; then
        perl_candidate="/usr/bin/perl"
    else
        perl_candidate=$(command -v perl 2>/dev/null || true)
    fi
    if [[ -n "$perl_candidate" && -x "$perl_candidate" ]]; then
        if "$perl_candidate" -MPOSIX -MTime::HiRes -e '1' < /dev/null >/dev/null 2>&1; then
            RMM_TIMEOUT_PERL_BIN="$perl_candidate"
        fi
    fi

    RMM_TIMEOUT_INITIALIZED="1"
    return 0
}

run_with_timeout() {
    local duration="${1:-0}"
    shift || true
    [[ $# -gt 0 ]] || return 2

    if [[ ! "$duration" =~ ^[0-9]+(\.[0-9]+)?$ ]] || [[ "$duration" =~ ^0+(\.0+)?$ ]]; then
        "$@"
        return $?
    fi

    if [[ "${RMM_TIMEOUT_INITIALIZED:-0}" != "1" ]]; then
        init_timeout_backend
    fi

    # External binaries only for timeout/perl backends; shell functions use shell fallback
    local is_shell_func="0"
    if declare -F "$1" >/dev/null 2>&1 && ! type -P "$1" >/dev/null 2>&1; then
        is_shell_func="1"
    fi

    if [[ "$is_shell_func" == "0" && -n "${RMM_TIMEOUT_BIN:-}" && -x "${RMM_TIMEOUT_BIN:-}" ]]; then
        local timeout_rc=0
        local timeout_started=$SECONDS
        local timeout_whole="${duration%%.*}"
        [[ "$timeout_whole" =~ ^[0-9]+$ ]] || timeout_whole=0
        { "$RMM_TIMEOUT_BIN" -k 2 "$duration" "$@" 2>&3 3>&-; } 3>&2 2>/dev/null || timeout_rc=$?
        if [[ $timeout_rc -eq 137 && $((SECONDS - timeout_started)) -ge $((10#$timeout_whole + 2)) ]]; then
            return 124
        fi
        return "$timeout_rc"
    fi

    if [[ "$is_shell_func" == "0" && -n "${RMM_TIMEOUT_PERL_BIN:-}" && -x "${RMM_TIMEOUT_PERL_BIN:-}" ]]; then
        "$RMM_TIMEOUT_PERL_BIN" -e '
            use strict;
            use warnings;
            use POSIX qw(:sys_wait_h setsid);
            use Time::HiRes qw(time sleep);

            my $duration = 0 + shift @ARGV;
            $duration = 1 if $duration <= 0;
            my $caller_pid = getppid();

            my $pid = fork();
            defined $pid or exit 125;

            if ($pid == 0) {
                setsid();
                exec @ARGV;
                exit 127;
            }

            my $shutdown_status = 0;
            $SIG{INT}  = sub { $shutdown_status ||= 130; };
            $SIG{TERM} = sub { $shutdown_status ||= 143; };
            $SIG{HUP}  = sub { $shutdown_status ||= 129; };
            $SIG{CHLD} = sub { };

            my $terminate_child = sub {
                my $sent = kill "TERM", -$pid;
                kill "TERM", $pid unless $sent;

                my $grace_deadline = time() + 2;
                while (time() < $grace_deadline) {
                    my $res = waitpid($pid, WNOHANG);
                    return if $res == $pid || $res == -1;
                    sleep 0.1;
                }

                $sent = kill "KILL", -$pid;
                kill "KILL", $pid unless $sent;
                waitpid($pid, 0);
            };

            my $deadline = time() + $duration;
            my $poll_interval = 0.01;

            while (1) {
                my $res = waitpid($pid, WNOHANG);
                if ($res == $pid) {
                    my $status = $?;
                    if (WIFEXITED($status)) {
                        exit WEXITSTATUS($status);
                    }
                    if (WIFSIGNALED($status)) {
                        exit 128 + WTERMSIG($status);
                    }
                    exit 1;
                }

                if ($shutdown_status || getppid() != $caller_pid) {
                    my $status = $shutdown_status || 143;
                    $terminate_child->();
                    exit $status;
                }

                if (time() >= $deadline) {
                    $terminate_child->();
                    exit 124;
                }

                sleep $poll_interval;
                $poll_interval *= 2;
                $poll_interval = 0.1 if $poll_interval > 0.1;
            }
        ' "$duration" "$@"
        return $?
    fi

    # Pure shell fallback (no eval)
    local cmd_pid=""
    local killer_pid=""
    local exit_code=0
    local timeout_marker=""
    timeout_marker=$(mktemp "${TMPDIR:-/tmp}/.rmm_tmo.XXXXXX" 2>/dev/null || true)

    "$@" <&0 &
    cmd_pid=$!

    (
        sleep "$duration"
        if kill -0 "$cmd_pid" 2>/dev/null; then
            if [[ -n "$timeout_marker" ]]; then
                printf '1\n' > "$timeout_marker" 2>/dev/null || true
            fi
            kill -TERM -"$cmd_pid" 2>/dev/null || kill -TERM "$cmd_pid" 2>/dev/null || true
            sleep 2
            if kill -0 "$cmd_pid" 2>/dev/null; then
                kill -KILL -"$cmd_pid" 2>/dev/null || kill -KILL "$cmd_pid" 2>/dev/null || true
            fi
        fi
    ) < /dev/null >/dev/null 2>&1 &
    killer_pid=$!

    wait "$cmd_pid" 2>/dev/null || exit_code=$?

    local timed_out="0"
    if [[ -n "$timeout_marker" ]]; then
        if [[ -s "$timeout_marker" ]]; then
            timed_out="1"
        fi
        rm -f -- "$timeout_marker" 2>/dev/null || true
    elif ! kill -0 "$killer_pid" 2>/dev/null && [[ $exit_code -eq 143 || $exit_code -eq 137 ]]; then
        timed_out="1"
    fi

    if kill -0 "$killer_pid" 2>/dev/null; then
        if command -v pkill >/dev/null 2>&1; then
            pkill -P "$killer_pid" 2>/dev/null || true
        fi
        kill "$killer_pid" 2>/dev/null || true
    fi
    wait "$killer_pid" 2>/dev/null || true

    if [[ "$timed_out" == "1" ]]; then
        return 124
    fi
    return "$exit_code"
}

probe_full_disk_access() {
    if [[ "${RMM_TEST_MODE:-0}" == "1" && -n "${RMM_TEST_FDA:-}" ]]; then
        local override=""
        override=$(to_lower "$RMM_TEST_FDA")
        case "$override" in
            granted | 1 | true | yes)
                HOST_FDA_STATUS="GRANTED"
                ;;
            *)
                HOST_FDA_STATUS="DENIED"
                ;;
        esac
        return 0
    fi

    local tcc_db=""
    tcc_db=$(rmm_path "/Library/Application Support/com.apple.TCC/TCC.db")
    if [[ -f "$tcc_db" && -r "$tcc_db" ]] && { : < "$tcc_db"; } 2>/dev/null; then
        HOST_FDA_STATUS="GRANTED"
    else
        HOST_FDA_STATUS="DENIED"
    fi
    return 0
}

is_network_volume_mounted() {
    local mount_cmd="mount"
    if [[ "${RMM_TEST_MODE:-0}" != "1" && -x /sbin/mount ]]; then
        mount_cmd="/sbin/mount"
    fi
    command -v "$mount_cmd" >/dev/null 2>&1 || return 0

    local table=""
    local rc=0
    table=$(run_with_timeout 5 "$mount_cmd" < /dev/null 2>/dev/null) || rc=$?
    [[ $rc -eq 0 && -n "$table" ]] || return 0

    local line=""
    local options=""
    local clean_opts=""
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        if [[ "$line" != *" ("*")" ]]; then
            return 0
        fi
        options="${line##* (}"
        options="${options%)}"
        clean_opts="${options// /}"
        case ",${clean_opts}," in
            *,autofs,*) continue ;;
            *,local,*) continue ;;
        esac
        return 0
    done <<< "$table"

    return 1
}

is_ac_power() {
    local pmset_cmd="pmset"
    if [[ "${RMM_TEST_MODE:-0}" != "1" && -x /usr/bin/pmset ]]; then
        pmset_cmd="/usr/bin/pmset"
    fi
    command -v "$pmset_cmd" >/dev/null 2>&1 || return 0

    local batt_out=""
    local rc=0
    batt_out=$(run_with_timeout 5 "$pmset_cmd" -g batt < /dev/null 2>/dev/null) || rc=$?
    if [[ $rc -ne 0 || -z "$batt_out" ]]; then
        return 0
    fi

    if [[ "$batt_out" == *"AC Power"* ]]; then
        return 0
    fi
    if [[ "$batt_out" == *"Battery Power"* || "$batt_out" == *"InternalBattery"* ]]; then
        return 1
    fi
    return 0
}

has_active_vpn_interface() {
    if [[ "${RMM_TEST_MODE:-0}" == "1" && -n "${RMM_TEST_VPN:-}" ]]; then
        local override=""
        override=$(to_lower "$RMM_TEST_VPN")
        case "$override" in
            1 | true | yes) return 0 ;;
            0 | false | no) return 1 ;;
        esac
    fi

    local ifconfig_cmd="ifconfig"
    if [[ "${RMM_TEST_MODE:-0}" != "1" && -x /sbin/ifconfig ]]; then
        ifconfig_cmd="/sbin/ifconfig"
    fi
    command -v "$ifconfig_cmd" >/dev/null 2>&1 || return 1

    local if_out=""
    local rc=0
    if_out=$(run_with_timeout 5 "$ifconfig_cmd" < /dev/null 2>/dev/null) || rc=$?
    [[ $rc -eq 0 && -n "$if_out" ]] || return 1

    local detected=1
    printf '%s\n' "$if_out" | LC_ALL=C awk '
        /^[A-Za-z0-9_.-]+:/ {
            iface = $1
            sub(/:$/, "", iface)
            in_vpn_if = (iface ~ /^(utun|ipsec|ppp)[0-9]*$/)
            if (in_vpn_if && index($0, "flags=") > 0 && index($0, "UP") == 0) {
                in_vpn_if = 0
            }
            next
        }
        in_vpn_if && /^[[:space:]]+inet[[:space:]]+[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/ {
            ip = $2
            if (ip !~ /^127\./ && ip !~ /^169\.254\./) {
                found = 1
                exit 0
            }
        }
        END { exit(found ? 0 : 1) }
    ' && detected=0 || detected=1

    return "$detected"
}

is_time_machine_running() {
    local tmutil_cmd="tmutil"
    if [[ "${RMM_TEST_MODE:-0}" != "1" && -x /usr/bin/tmutil ]]; then
        tmutil_cmd="/usr/bin/tmutil"
    fi
    command -v "$tmutil_cmd" >/dev/null 2>&1 || return 1

    local tm_out=""
    local rc=0
    tm_out=$(run_with_timeout 5 "$tmutil_cmd" status < /dev/null 2>/dev/null) || rc=$?
    [[ $rc -eq 0 && -n "$tm_out" ]] || return 1

    local re='(^|[^A-Za-z0-9_])Running[[:space:]]*=[[:space:]]*(1|true|TRUE|yes|YES)([^A-Za-z0-9_]|$)'
    local line=""
    while IFS= read -r line; do
        line="${line//$'\r'/}"
        if [[ "$line" =~ $re ]]; then
            return 0
        fi
    done <<< "$tm_out"

    return 1
}

is_software_update_active() {
    local ps_cmd="ps"
    if [[ "${RMM_TEST_MODE:-0}" != "1" && -x /bin/ps ]]; then
        ps_cmd="/bin/ps"
    fi
    command -v "$ps_cmd" >/dev/null 2>&1 || return 1

    local ps_comm=""
    local ps_cmd_out=""
    ps_comm=$(run_with_timeout 5 "$ps_cmd" -eo comm= < /dev/null 2>/dev/null || true)
    ps_cmd_out=$(run_with_timeout 5 "$ps_cmd" -ax -o command= < /dev/null 2>/dev/null || true)

    local combined="${ps_comm}"$'\n'"${ps_cmd_out}"
    [[ -n "$combined" ]] || return 1

    printf '%s\n' "$combined" | LC_ALL=C awk '
        {
            low = tolower($0)
            if (index(low, "datto-rmm-macos-maintenance") > 0) next
            if (low ~ /(^|\/)(ps|grep|awk|sed)[[:space:]]*$/) next
            if (low ~ /(^|[[:space:]]|\/)(softwareupdated|softwareupdate|installassistant|osinstallersetupd|macos installer)($|[[:space:]]|\/|\.app)/) {
                found = 1
                exit 0
            }
        }
        END { exit(found ? 0 : 1) }
    '
}

get_lsregister_path() {
    if [[ -n "${RMM_LSREGISTER_PATH+x}" ]]; then
        printf '%s\n' "$RMM_LSREGISTER_PATH"
        return 0
    fi

    local p1=""
    local p2=""
    local p3=""
    p1=$(rmm_path "/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister")
    p2=$(rmm_path "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister")
    p3=$(rmm_path "/System/Library/CoreServices/Frameworks/LaunchServices.framework/Support/lsregister")

    local candidate=""
    for candidate in "$p1" "$p2" "$p3"; do
        if [[ -n "$candidate" && -x "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done

    printf '\n'
    return 0
}

run_environment_probes() {
    probe_full_disk_access

    if is_network_volume_mounted; then
        HOST_NETWORK_VOL_MOUNTED="0"
    else
        HOST_NETWORK_VOL_MOUNTED="1"
    fi

    if has_active_vpn_interface; then
        HOST_VPN_ACTIVE="0"
    else
        HOST_VPN_ACTIVE="1"
    fi

    if is_ac_power; then
        HOST_AC_POWER="0"
    else
        HOST_AC_POWER="1"
    fi

    if is_time_machine_running; then
        HOST_TM_RUNNING="0"
    else
        HOST_TM_RUNNING="1"
    fi

    if is_software_update_active; then
        HOST_SWUPDATE_ACTIVE="0"
    else
        HOST_SWUPDATE_ACTIVE="1"
    fi

    return 0
}

# === MODULE: 30_core_safety_and_file_ops.sh ===
# ============================================================================
# Module: 30_core_safety_and_file_ops.sh
# Purpose: BSD metadata helpers, MDM/EDR/RMM & Apple system path protection,
#          PureMac-style symlink-resolved custom exclusion overlap, mutable
#          ancestor checks, process/lsof/SQLite open-handle guards, and safe
#          atomic deletion wrappers for system and per-user paths.
# ============================================================================

set -uo pipefail

if [[ -z "${_RMM_30_LOADED:-}" ]]; then
    _RMM_30_LOADED=1
    LAST_CLEAN_COUNT="${LAST_CLEAN_COUNT:-0}"
    LAST_CLEAN_KB="${LAST_CLEAN_KB:-0}"
fi

_rmm_stat_cmd() {
    if [[ "${RMM_TEST_MODE:-0}" != "1" && -x /usr/bin/stat ]]; then
        printf '/usr/bin/stat\n'
    else
        printf 'stat\n'
    fi
}

get_file_uid() {
    local path="${1:-}"
    [[ -n "$path" ]] || { printf '\n'; return 1; }
    local stat_cmd=""
    stat_cmd=$(_rmm_stat_cmd)

    local out=""
    out=$("$stat_cmd" -f%u "$path" 2>/dev/null) || out=""
    if [[ "$out" =~ ^[0-9]+$ ]]; then
        printf '%s\n' "$out"
        return 0
    fi
    if [[ "${RMM_TEST_MODE:-0}" == "1" ]]; then
        out=$("$stat_cmd" -c%u "$path" 2>/dev/null) || out=""
        if [[ "$out" =~ ^[0-9]+$ ]]; then
            printf '%s\n' "$out"
            return 0
        fi
    fi
    printf '\n'
    return 1
}

get_file_mode() {
    local path="${1:-}"
    [[ -n "$path" ]] || { printf '\n'; return 1; }
    local stat_cmd=""
    stat_cmd=$(_rmm_stat_cmd)

    local out=""
    out=$("$stat_cmd" -f%Lp "$path" 2>/dev/null) || out=""
    if [[ "$out" =~ ^[0-7]+$ ]]; then
        printf '%s\n' "$out"
        return 0
    fi
    if [[ "${RMM_TEST_MODE:-0}" == "1" ]]; then
        out=$("$stat_cmd" -c%a "$path" 2>/dev/null) || out=""
        if [[ "$out" =~ ^[0-7]+$ ]]; then
            printf '%s\n' "$out"
            return 0
        fi
    fi
    printf '\n'
    return 1
}

get_file_mtime() {
    local path="${1:-}"
    [[ -n "$path" ]] || { printf '0\n'; return 1; }
    local stat_cmd=""
    stat_cmd=$(_rmm_stat_cmd)

    local out=""
    out=$("$stat_cmd" -f%m "$path" 2>/dev/null) || out=""
    if [[ "$out" =~ ^[0-9]+$ ]]; then
        printf '%s\n' "$out"
        return 0
    fi
    if [[ "${RMM_TEST_MODE:-0}" == "1" ]]; then
        out=$("$stat_cmd" -c%Y "$path" 2>/dev/null) || out=""
        if [[ "$out" =~ ^[0-9]+$ ]]; then
            printf '%s\n' "$out"
            return 0
        fi
    fi
    printf '0\n'
    return 1
}

_rmm_ascii_lower() {
    local _out_var="$1"
    local _val="${2:-}"
    _val="${_val//A/a}"
    _val="${_val//B/b}"
    _val="${_val//C/c}"
    _val="${_val//D/d}"
    _val="${_val//E/e}"
    _val="${_val//F/f}"
    _val="${_val//G/g}"
    _val="${_val//H/h}"
    _val="${_val//I/i}"
    _val="${_val//J/j}"
    _val="${_val//K/k}"
    _val="${_val//L/l}"
    _val="${_val//M/m}"
    _val="${_val//N/n}"
    _val="${_val//O/o}"
    _val="${_val//P/p}"
    _val="${_val//Q/q}"
    _val="${_val//R/r}"
    _val="${_val//S/s}"
    _val="${_val//T/t}"
    _val="${_val//U/u}"
    _val="${_val//V/v}"
    _val="${_val//W/w}"
    _val="${_val//X/x}"
    _val="${_val//Y/y}"
    _val="${_val//Z/z}"
    printf -v "$_out_var" '%s' "$_val"
}

_rmm_normalize_path() {
    local p="${1:-}"
    local slash="/"
    local dbl="//"
    while [[ "$p" == *"$dbl"* ]]; do
        p="${p//"$dbl"/$slash}"
    done
    while [[ "$p" == *"/./"* ]]; do
        p="${p//\/.\//$slash}"
    done
    while [[ "$p" == */. ]]; do
        p="${p%/.}"
        [[ -n "$p" ]] || p="/"
    done
    if [[ "$p" != "/" ]]; then
        p="${p%/}"
        [[ -n "$p" ]] || p="/"
    fi
    printf '%s\n' "$p"
}

_rmm_strip_logical() {
    local p="${1:-}"
    local stripped=""
    stripped=$(rmm_strip_test_root "$p")
    if [[ "${RMM_TEST_MODE:-0}" == "1" && -n "${RMM_TEST_ROOT:-}" && "$stripped" == "$p" ]]; then
        local test_root="${RMM_TEST_ROOT%/}"
        if [[ "${_RMM_PHYS_ROOT_KEY:-}" != "$test_root" ]]; then
            _RMM_PHYS_ROOT_KEY="$test_root"
            _RMM_PHYS_ROOT_VAL=""
            if [[ -d "$test_root" ]]; then
                _RMM_PHYS_ROOT_VAL=$(cd -P "$test_root" 2>/dev/null && pwd -P) || _RMM_PHYS_ROOT_VAL=""
            fi
        fi
        if [[ -n "${_RMM_PHYS_ROOT_VAL:-}" && "$_RMM_PHYS_ROOT_VAL" != "/" ]]; then
            if [[ "$p" == "$_RMM_PHYS_ROOT_VAL" ]]; then
                stripped="/"
            elif [[ "$p" == "$_RMM_PHYS_ROOT_VAL/"* ]]; then
                stripped="${p#"$_RMM_PHYS_ROOT_VAL"}"
            fi
        fi
    fi
    _rmm_normalize_path "$stripped"
}

# PureMac CleanupExclusions.swift symlink-resolved path algorithm adapted to Bash 3.2:
# Walks up to the deepest existing ancestor, resolves symlinks physically via cd -P/pwd -P
# (and readlink chain for file/broken symlinks), and re-attaches non-existent suffix parts.
_rmm_resolve_physical_path() {
    local raw="${1:-}"
    [[ "$raw" == /* ]] || {
        printf '%s\n' "$raw"
        return 0
    }
    local norm=""
    norm=$(_rmm_normalize_path "$raw")
    local ancestor="$norm"
    local suffix=""

    while [[ "$ancestor" != "/" && ! -e "$ancestor" && ! -L "$ancestor" ]]; do
        suffix="/${ancestor##*/}${suffix}"
        ancestor="${ancestor%/*}"
        [[ -n "$ancestor" ]] || ancestor="/"
    done

    local resolved_ancestor="$ancestor"
    if [[ -L "$ancestor" && ! -d "$ancestor" ]]; then
        local target="$ancestor"
        local link=""
        local hops=0
        while [[ -L "$target" && $hops -lt 40 ]]; do
            link=$(readlink "$target" 2>/dev/null) || break
            if [[ "$link" != /* ]]; then
                local ldir="${target%/*}"
                [[ -n "$ldir" ]] || ldir="/"
                link="${ldir%/}/${link}"
            fi
            target=$(_rmm_normalize_path "$link")
            hops=$((hops + 1))
        done
        ancestor="$target"
    fi

    if [[ -d "$ancestor" ]]; then
        resolved_ancestor=$(cd -P "$ancestor" 2>/dev/null && pwd -P) || resolved_ancestor="$ancestor"
    elif [[ "$ancestor" != "/" ]]; then
        local pdir="${ancestor%/*}"
        [[ -n "$pdir" ]] || pdir="/"
        local base="${ancestor##*/}"
        local rpdir=""
        if [[ -d "$pdir" ]]; then
            rpdir=$(cd -P "$pdir" 2>/dev/null && pwd -P) || rpdir="$pdir"
        else
            rpdir="$pdir"
        fi
        if [[ "$rpdir" == "/" ]]; then
            resolved_ancestor="/${base}"
        else
            resolved_ancestor="${rpdir%/}/${base}"
        fi
    fi

    local combined=""
    if [[ -z "$suffix" ]]; then
        combined="$resolved_ancestor"
    elif [[ "$resolved_ancestor" == "/" ]]; then
        combined="$suffix"
    else
        combined="${resolved_ancestor%/}${suffix}"
    fi
    _rmm_normalize_path "$combined"
}

_rmm_is_static_protected_logical() {
    local cand="${1:-}"
    [[ -n "$cand" ]] || return 0
    local lower=""
    _rmm_ascii_lower lower "$cand"

    # Explicit safe cleanup targets inside otherwise-protected system trees
    case "$lower" in
        /usr/local/var/log/?* | /opt/homebrew/var/log/?*)
            # Still fall through to MDM/EDR/custom exclusion checks below
            ;;
        /library/apple/usr/share/rosetta/rosetta_update_bundle | \
            /library/apple/usr/share/rosetta/rosetta_update_bundle/*)
            ;;
        /library/application\ support/com.apple.idleassetsd/customer/*/?*)
            ;;
        # Critical macOS system directories and OS subtrees
        / | \
            /system | /system/* | \
            /usr | /usr/* | \
            /bin | /bin/* | \
            /sbin | /sbin/* | \
            /etc | /etc/* | /private/etc | /private/etc/* | \
            /dev | /dev/* | \
            /volumes | /network | /cores | \
            /opt | /opt/homebrew | /opt/homebrew/var | /opt/homebrew/var/log | \
            /var | /var/db | /var/db/* | /var/root | /var/audit | /var/audit/* | /var/tmp | /var/log | \
            /private | /private/var | /private/var/db | /private/var/db/* | /private/var/root | \
            /private/var/folders | /private/var/audit | /private/var/audit/* | \
            /private/var/tmp | /private/tmp | /private/var/log | /private/var/log/asl | \
            /tmp | \
            /library | /library/preferences | /library/preferences/* | \
            /library/keychains | /library/keychains/* | \
            /library/extensions | /library/extensions/* | \
            /library/launchagents | /library/launchagents/* | \
            /library/launchdaemons | /library/launchdaemons/* | \
            /library/application\ support | \
            /library/caches | /library/logs | /library/logs/diagnosticreports | \
            /library/apple | /library/apple/* | \
            /library/application\ support/com.apple.idleassetsd | \
            /library/application\ support/com.apple.idleassetsd/customer | \
            /applications | /applications/utilities | \
            /applications/safari.app | /applications/safari.app/* | \
            /applications/finder.app | /applications/finder.app/* | \
            /users | /users/shared | /users/guest | /users/guest/*)
            return 0
            ;;
    esac

    # Protect every top-level user home directory (/Users/<name>)
    if [[ "$lower" == /users/* && "$lower" != /users/*/* ]]; then
        return 0
    fi

    # Protect com.apple.* inside system /Library/Caches and /Library/Logs, plus Install*.log and own logs/locks
    case "$lower" in
        /library/caches/com.apple.* | \
            /library/logs/com.apple.* | \
            /library/logs/install*.log | \
            /library/logs/dattormm-macmaintenance | \
            /library/logs/dattormm-macmaintenance/* | \
            /var/run/datto-mac-maint.lock | \
            /var/run/datto-mac-maint.lock/* | \
            /private/var/run/datto-mac-maint.lock | \
            /private/var/run/datto-mac-maint.lock/*)
            return 0
            ;;
    esac

    # Permanent Enterprise RMM / MDM / EDR / Security / Active PowerLog exclusions
    case "$lower" in
        *centrastage* | *datto* | *kaseya* | *aem* | *huntress* | \
            *crowdstrike* | *sentinel* | *jamf* | *kandji* | *mosyle* | *munki* | \
            *microsoft.autoupdate* | *defender* | *wdav* | *sophos* | *malwarebytes* | \
            *carbonblack* | *cbdefense* | *okta* | *1password* | \
            *com.eset.* | *com.paloaltonetworks.* | *globalprotect* | \
            *com.cisco.anyconnect* | *com.cisco.secureclient* | *com.kolide.* | \
            *powerlog*.plsql* | *perfpowertelemetry/*/current*)
            return 0
            ;;
    esac

    # Credential stores, sensitive Apple UI caches, and browser/user durable state
    case "$lower" in
        */.ssh | */.ssh/* | */.gnupg | */.gnupg/* | */.aws | */.aws/* | \
            *agilebits* | *bitwarden* | *lastpass* | *dashlane* | \
            */library/keychains | */library/keychains/* | \
            */library/preferences | */library/preferences/* | \
            */library/launchagents | */library/launchagents/* | \
            */library/accounts | */library/accounts/* | \
            */library/calendars | */library/calendars/* | \
            */library/contacts | */library/contacts/* | \
            */library/mail | */library/mail/* | \
            */library/mobile\ documents* | */library/cloudstorage* | \
            */library/safari | */library/safari/* | \
            */library/cookies | */library/cookies/* | \
            */local\ storage | */local\ storage/* | \
            */local\ extension\ settings | */local\ extension\ settings/* | \
            */sync\ extension\ settings | */sync\ extension\ settings/* | \
            */managed\ extension\ settings | */managed\ extension\ settings/* | \
            */service\ worker/scriptcache* | */service\ worker/database* | \
            */library/caches/com.apple.finder* | */library/caches/com.apple.dock* | \
            */library/caches/com.apple.systempreferences* | */library/caches/com.apple.systemsettings* | \
            */library/caches/com.apple.controlcenter* | */library/caches/com.apple.settings* | \
            */library/caches/com.apple.notes* | */library/caches/com.apple.fontregistry* | \
            */library/caches/com.apple.spotlight* | */library/caches/cloudkit* | \
            */library/caches/com.apple.bird* | */library/caches/com.apple.clouddocs* | \
            */library/caches/com.apple.coreaudio* | */library/caches/com.apple.audio.* | \
            */library/caches/com.apple.containermanagerd* | */library/caches/com.apple.homed* | \
            */library/caches/com.apple.homekit*)
            return 0
            ;;
    esac

    return 1
}

_rmm_matches_custom_exclusion() {
    local cand_logical="${1:-}"
    local cand_phys_logical="${2:-}"
    [[ ${#CUSTOM_EXCLUSION_PATTERNS[@]} -gt 0 ]] || return 1

    local cand_base="${cand_logical##*/}"
    local pat=""
    local pat_exp=""
    local pat_logical=""
    local pat_phys=""
    local pat_phys_logical=""
    local cand=""
    local excl_root=""

    for pat in "${CUSTOM_EXCLUSION_PATTERNS[@]}"; do
        [[ -n "$pat" ]] || continue
        pat_exp="$pat"
        if [[ "$pat_exp" == "~/"* ]]; then
            pat_exp="/Users/*/${pat_exp#~/}"
        elif [[ "$pat_exp" == "~" ]]; then
            continue
        fi

        # Glob pattern matching (when pattern contains *, ?, or [)
        if [[ "$pat_exp" == *"*"* || "$pat_exp" == *"?"* || "$pat_exp" == *"["* ]]; then
            local pat_glob="$pat_exp"
            if [[ "$pat_glob" == /* ]]; then
                pat_glob=$(_rmm_strip_logical "$pat_glob")
            fi
            # shellcheck disable=SC2053
            if [[ "$cand_logical" == $pat_glob || "$cand_logical" == $pat_glob/* || \
                "$cand_phys_logical" == $pat_glob || "$cand_phys_logical" == $pat_glob/* ]]; then
                return 0
            fi
            if [[ "$pat_glob" != */* ]]; then
                # shellcheck disable=SC2053
                if [[ "$cand_base" == $pat_glob || \
                    "$cand_logical" == */$pat_glob || "$cand_logical" == */$pat_glob/* || \
                    "$cand_phys_logical" == */$pat_glob || "$cand_phys_logical" == */$pat_glob/* ]]; then
                    return 0
                fi
            fi
            continue
        fi

        # Literal path matching with PureMac symlink-resolved ancestor/descendant overlap
        if [[ "$pat_exp" == /* ]]; then
            pat_logical=$(_rmm_strip_logical "$pat_exp")
            pat_phys=$(_rmm_resolve_physical_path "$(rmm_path "$pat_logical")")
            pat_phys_logical=$(_rmm_strip_logical "$pat_phys")
            if [[ "$pat_exp" != "$pat_logical" ]]; then
                local pat_raw_phys=""
                pat_raw_phys=$(_rmm_resolve_physical_path "$pat_exp")
                local pat_raw_phys_logical=""
                pat_raw_phys_logical=$(_rmm_strip_logical "$pat_raw_phys")
                if [[ "$cand_logical" == "$pat_raw_phys_logical" || \
                    "$cand_logical" == "$pat_raw_phys_logical/"* || \
                    "$pat_raw_phys_logical" == "$cand_logical/"* ]]; then
                    return 0
                fi
            fi

            for excl_root in "$pat_logical" "$pat_phys_logical"; do
                [[ -n "$excl_root" ]] || continue
                for cand in "$cand_logical" "$cand_phys_logical"; do
                    [[ -n "$cand" ]] || continue
                    if [[ "$excl_root" == "/" || "$cand" == "$excl_root" || \
                        "$cand" == "$excl_root/"* || "$excl_root" == "$cand/"* ]]; then
                        return 0
                    fi
                done
            done
        else
            # Bare name without slash matches basename or path component
            if [[ "$cand_base" == "$pat_exp" || \
                "$cand_logical" == *"/$pat_exp" || "$cand_logical" == *"/$pat_exp/"* ]]; then
                return 0
            fi
        fi
    done

    return 1
}

_rmm_path_has_symlink_component() {
    local p="${1:-}"
    local stop="${2:-/}"
    while [[ -n "$p" && "$p" != "$stop" && "$p" != "/" ]]; do
        if [[ -L "$p" ]]; then
            return 0
        fi
        p="${p%/*}"
        [[ -n "$p" ]] || p="/"
    done
    return 1
}

is_protected_path() {
    local raw_path="${1:-}"
    [[ -n "$raw_path" ]] || return 0

    local norm_raw=""
    norm_raw=$(_rmm_normalize_path "$raw_path")
    local logical_path=""
    logical_path=$(_rmm_strip_logical "$norm_raw")

    if _rmm_is_static_protected_logical "$logical_path"; then
        return 0
    fi

    local stop_root="/"
    if [[ "${RMM_TEST_MODE:-0}" == "1" && -n "${RMM_TEST_ROOT:-}" ]]; then
        stop_root="${RMM_TEST_ROOT%/}"
        [[ -n "$stop_root" ]] || stop_root="/"
    fi

    local phys_logical="$logical_path"
    if [[ ${#CUSTOM_EXCLUSION_PATTERNS[@]} -gt 0 ]] || _rmm_path_has_symlink_component "$norm_raw" "$stop_root"; then
        local phys_raw=""
        phys_raw=$(_rmm_resolve_physical_path "$norm_raw")
        phys_logical=$(_rmm_strip_logical "$phys_raw")
        if [[ "$phys_logical" != "$logical_path" ]] && _rmm_is_static_protected_logical "$phys_logical"; then
            return 0
        fi
        if _rmm_matches_custom_exclusion "$logical_path" "$phys_logical"; then
            return 0
        fi
    fi

    return 1
}

validate_path_for_deletion() {
    local path="${1:-}"
    if [[ -z "$path" ]]; then
        log_error "SAFETY" "Path validation failed: empty path"
        return 1
    fi
    if [[ "$path" != /* ]]; then
        log_error "SAFETY" "Path validation failed: path must be absolute: $path"
        return 1
    fi
    if [[ "$path" =~ [[:cntrl:]] ]] || [[ "$path" == *$'\n'* ]]; then
        log_error "SAFETY" "Path validation failed: control character in path"
        return 1
    fi
    local trav_re='(^|/)\.\.(/|$)'
    if [[ "$path" =~ $trav_re ]]; then
        log_error "SAFETY" "Path validation failed: traversal '..' rejected: $path"
        return 1
    fi
    if [[ -L "$path" ]]; then
        log_error "SAFETY" "Path validation failed: refusing symlink target: $path"
        return 1
    fi

    # Reject symlinked intermediate ancestors below stop_root
    local stop_root=""
    stop_root=$(_rmm_normalize_path "$(rmm_path "/")")
    local norm_path=""
    norm_path=$(_rmm_normalize_path "$path")
    local probe="${norm_path%/*}"
    [[ -n "$probe" ]] || probe="/"
    while [[ "$probe" != "$stop_root" && "$probe" != "/" ]]; do
        if [[ -L "$probe" ]]; then
            # On real macOS, top-level /var, /tmp, /etc are standard OS symlinks to /private/*
            if [[ "${RMM_TEST_MODE:-0}" != "1" ]] && \
                [[ "$probe" == "/var" || "$probe" == "/tmp" || "$probe" == "/etc" ]]; then
                :
            else
                log_error "SAFETY" "Path validation failed: symlinked ancestor rejected: $probe"
                return 1
            fi
        fi
        probe="${probe%/*}"
        [[ -n "$probe" ]] || probe="/"
    done

    if is_protected_path "$norm_path"; then
        log_debug "SAFETY" "Path validation refused protected path: $norm_path"
        return 1
    fi

    return 0
}

# Returns 0 if any ancestor directory up to stop_root is mutable/unsafe, 1 if safe/immutable.
path_has_mutable_ancestor() {
    local path="${1:-}"
    [[ -n "$path" && "$path" == /* ]] || return 0

    local stop_root=""
    stop_root=$(_rmm_normalize_path "$(rmm_path "/")")
    local norm_path=""
    norm_path=$(_rmm_normalize_path "$path")
    local probe="${norm_path%/*}"
    [[ -n "$probe" ]] || probe="/"

    local real_uid=""
    real_uid=$(id -u 2>/dev/null || echo "")
    local mock_euid=""
    mock_euid=$(rmm_euid 2>/dev/null || echo "")

    local owner_uid=""
    local mode=""
    while true; do
        if [[ -L "$probe" ]]; then
            return 0
        fi

        owner_uid=$(get_file_uid "$probe") || return 0
        mode=$(get_file_mode "$probe") || return 0
        if [[ ! "$owner_uid" =~ ^[0-9]+$ || ! "$mode" =~ ^[0-7]+$ ]]; then
            return 0
        fi

        if [[ "${RMM_TEST_MODE:-0}" == "1" ]]; then
            if [[ "$owner_uid" -ne 0 ]] && \
                [[ -z "$real_uid" || "$owner_uid" -ne "$real_uid" ]] && \
                [[ -z "$mock_euid" || "$owner_uid" -ne "$mock_euid" ]]; then
                return 0
            fi
        else
            if [[ "$owner_uid" -ne 0 ]]; then
                return 0
            fi
        fi

        if (((8#$mode & 0022) != 0)); then
            return 0
        fi

        if [[ "$probe" == "$stop_root" || "$probe" == "/" ]]; then
            break
        fi
        probe="${probe%/*}"
        [[ -n "$probe" ]] || probe="/"
    done

    return 1
}

process_is_running() {
    local name_pattern="${1:-}"
    [[ -n "$name_pattern" ]] || return 1

    local ps_cmd="ps"
    if [[ "${RMM_TEST_MODE:-0}" != "1" && -x /bin/ps ]]; then
        ps_cmd="/bin/ps"
    fi
    command -v "$ps_cmd" >/dev/null 2>&1 || return 1

    local ps_comm=""
    ps_comm=$(run_with_timeout 3 "$ps_cmd" -eo comm= < /dev/null 2>/dev/null || true)

    local combined="$ps_comm"
    if [[ -z "${MOCK_MACOS_CONFIG:-}" ]]; then
        local ps_cmds=""
        ps_cmds=$(run_with_timeout 3 "$ps_cmd" -ax -o command= < /dev/null 2>/dev/null || true)
        combined="${ps_comm}"$'\n'"${ps_cmds}"
    fi
    [[ -n "$combined" ]] || return 1

    local matched=1
    printf '%s\n' "$combined" | LC_ALL=C awk -v pat="$name_pattern" '
        BEGIN {
            lpat = tolower(pat)
            gsub(/[\\^$.|?*+()\[\]{}]/, "\\\\&", lpat)
        }
        {
            low = tolower($0)
            if (low == "") next
            if (index(low, "datto-rmm-macos-maintenance") > 0) next
            if (low ~ /^[[:space:]]*(ps|grep|awk|sed|tr)[[:space:]]*$/) next
            if (low ~ /(^|\/)(ps|grep|awk|sed)[[:space:]]/) next
            # Exact basename match or delimited token/app-bundle match
            n = split(low, parts, "/")
            base = parts[n]
            if (base == tolower(pat)) {
                found = 1
                exit 0
            }
            if (low ~ ("(^|[[:space:]]|/)" lpat "($|[[:space:]]|/|\\.app)")) {
                found = 1
                exit 0
            }
        }
        END { exit(found ? 0 : 1) }
    ' && matched=0 || matched=1

    return "$matched"
}

path_has_open_handle() {
    local target="${1:-}"
    [[ -n "$target" ]] || return 1
    [[ -e "$target" || -L "$target" ]] || return 1

    local lsof_cmd="lsof"
    if [[ "${RMM_TEST_MODE:-0}" != "1" && -x /usr/sbin/lsof ]]; then
        lsof_cmd="/usr/sbin/lsof"
    fi
    command -v "$lsof_cmd" >/dev/null 2>&1 || return 1

    local lsof_rc=0
    local out=""
    if [[ -d "$target" ]]; then
        out=$(run_with_timeout 3 "$lsof_cmd" +D "$target" < /dev/null 2>/dev/null) || lsof_rc=$?
    else
        out=$(run_with_timeout 3 "$lsof_cmd" -- "$target" < /dev/null 2>/dev/null) || lsof_rc=$?
    fi

    if [[ $lsof_rc -eq 0 ]]; then
        return 0
    fi
    if [[ $lsof_rc -eq 124 || $lsof_rc -ge 2 ]]; then
        # Fail closed on timeout or lsof failure
        return 0
    fi
    if [[ -n "$out" ]]; then
        return 0
    fi
    return 1
}

is_sqlite_family_in_use() {
    local target="${1:-}"
    [[ -n "$target" ]] || return 1

    local lower_target=""
    _rmm_ascii_lower lower_target "$target"
    local base_lower="$lower_target"
    local base="$target"

    case "$lower_target" in
        *-wal)
            base="${target%-*}"
            base_lower="${lower_target%-wal}"
            ;;
        *-shm)
            base="${target%-*}"
            base_lower="${lower_target%-shm}"
            ;;
        *-journal)
            base="${target%-*}"
            base_lower="${lower_target%-journal}"
            ;;
    esac

    case "$base_lower" in
        *.db | *.sqlite | *.sqlite3) ;;
        *) return 1 ;;
    esac

    local -a family=()
    local member=""
    for member in "$base" "${base}-wal" "${base}-shm" "${base}-journal"; do
        if [[ -e "$member" ]]; then
            family[${#family[@]}]="$member"
        fi
    done
    [[ ${#family[@]} -gt 0 ]] || return 1

    local lsof_cmd="lsof"
    if [[ "${RMM_TEST_MODE:-0}" != "1" && -x /usr/sbin/lsof ]]; then
        lsof_cmd="/usr/sbin/lsof"
    fi
    command -v "$lsof_cmd" >/dev/null 2>&1 || return 1

    local lsof_rc=0
    local out=""
    out=$(run_with_timeout 3 "$lsof_cmd" -- "${family[@]}" < /dev/null 2>/dev/null) || lsof_rc=$?
    if [[ $lsof_rc -eq 0 || $lsof_rc -eq 124 || $lsof_rc -ge 2 ]]; then
        return 0
    fi
    if [[ -n "$out" ]]; then
        return 0
    fi
    return 1
}

_rmm_dir_has_sqlite_in_use() {
    local dir="${1:-}"
    [[ -d "$dir" && ! -L "$dir" ]] || return 1

    local find_cmd="find"
    if [[ "${RMM_TEST_MODE:-0}" != "1" && -x /usr/bin/find ]]; then
        find_cmd="/usr/bin/find"
    fi

    local entry=""
    while IFS= read -r -d '' entry; do
        if is_sqlite_family_in_use "$entry"; then
            return 0
        fi
    done < <("$find_cmd" -P "$dir" -maxdepth 2 -type f \
        \( -iname '*.db' -o -iname '*.sqlite' -o -iname '*.sqlite3' -o -iname '*-wal' -o -iname '*-shm' \) \
        -print0 2>/dev/null)

    return 1
}

_rmm_system_tmp_sticky_file_ok() {
    local norm_path="${1:-}"
    [[ ! -d "$norm_path" ]] || return 1
    local parent="${norm_path%/*}"
    [[ -n "$parent" ]] || parent="/"
    local logical_parent=""
    logical_parent=$(_rmm_strip_logical "$parent")
    case "$logical_parent" in
        /private/tmp | /private/var/tmp) ;;
        *) return 1 ;;
    esac

    local p_uid=""
    local p_mode=""
    p_uid=$(get_file_uid "$parent") || return 1
    p_mode=$(get_file_mode "$parent") || return 1
    [[ "$p_uid" =~ ^[0-9]+$ && "$p_mode" =~ ^[0-7]+$ ]] || return 1
    if [[ "${RMM_TEST_MODE:-0}" != "1" && "$p_uid" -ne 0 ]]; then
        return 1
    fi
    (((8#$p_mode & 01000) != 0)) || return 1
    if path_has_mutable_ancestor "$parent"; then
        return 1
    fi
    return 0
}

safe_remove_system_path() {
    local path="${1:-}"
    local category="${2:-system}"
    local label="${3:-$path}"

    LAST_CLEAN_COUNT=0
    LAST_CLEAN_KB=0

    local norm_path=""
    norm_path=$(_rmm_normalize_path "$path")

    if ! validate_path_for_deletion "$norm_path"; then
        return 1
    fi

    if [[ ! -e "$norm_path" && ! -L "$norm_path" ]]; then
        return 0
    fi
    if [[ -L "$norm_path" ]]; then
        record_warning "SAFETY" "Refusing symlinked system target: $norm_path"
        return 1
    fi

    if path_has_mutable_ancestor "$norm_path"; then
        if ! _rmm_system_tmp_sticky_file_ok "$norm_path"; then
            record_warning "SAFETY" "Skipped system path with mutable ancestor: $norm_path"
            return 1
        fi
    fi

    if is_sqlite_family_in_use "$norm_path" || _rmm_dir_has_sqlite_in_use "$norm_path"; then
        log_debug "SAFETY" "Skipping path with active SQLite handle: $norm_path"
        return 1
    fi

    if path_has_open_handle "$norm_path"; then
        log_debug "SAFETY" "Skipping path with open file handle: $norm_path"
        return 1
    fi

    local size_kb=0
    size_kb=$(get_path_size_kb "$norm_path")
    local size_human=""
    size_human=$(bytes_to_human_kb "$size_kb")

    if [[ "${CFG_DRY_RUN:-0}" == "1" ]]; then
        log_info "CLEAN" "[DRY-RUN] Would remove ${label}: ${norm_path} (${size_human})"
        record_reclaimed_kb "$category" "$size_kb" 1
        LAST_CLEAN_COUNT=1
        LAST_CLEAN_KB="$size_kb"
        return 0
    fi

    if [[ -L "$norm_path" ]]; then
        record_warning "SAFETY" "Refusing target replaced with symlink before removal: $norm_path"
        return 1
    fi

    local rm_err=""
    local rm_rc=0
    rm_err=$(rm -rf -- "$norm_path" 2>&1) || rm_rc=$?
    if [[ $rm_rc -ne 0 ]]; then
        log_warn "CLEAN" "Failed to remove ${label} (${norm_path}): ${rm_err}"
        return 1
    fi

    log_info "CLEAN" "Removed ${label}: ${norm_path} (${size_human})"
    record_reclaimed_kb "$category" "$size_kb" 1
    LAST_CLEAN_COUNT=1
    LAST_CLEAN_KB="$size_kb"
    return 0
}

safe_remove_user_path() {
    local path="${1:-}"
    local user_home="${2:-}"
    local user_uid="${3:-}"
    local category="${4:-users}"
    local label="${5:-$path}"

    LAST_CLEAN_COUNT=0
    LAST_CLEAN_KB=0

    if [[ -z "$path" || -z "$user_home" || -z "$user_uid" ]]; then
        log_error "SAFETY" "safe_remove_user_path missing required arguments"
        return 1
    fi
    if [[ ! "$user_uid" =~ ^[0-9]+$ ]]; then
        log_error "SAFETY" "safe_remove_user_path invalid user_uid: $user_uid"
        return 1
    fi

    local norm_home=""
    local norm_path=""
    norm_home=$(_rmm_normalize_path "$(rmm_path "$user_home")")
    norm_path=$(_rmm_normalize_path "$(rmm_path "$path")")

    if [[ ! -d "$norm_home" || -L "$norm_home" ]]; then
        log_warn "SAFETY" "Skipping user cleanup: invalid or symlinked user home $norm_home"
        return 1
    fi

    if [[ "$norm_path" == "$norm_home" || "$norm_path" != "$norm_home/"?* ]]; then
        log_error "SAFETY" "Refusing user path outside home ($norm_home): $norm_path"
        return 1
    fi

    if ! validate_path_for_deletion "$norm_path"; then
        return 1
    fi

    if [[ ! -e "$norm_path" && ! -L "$norm_path" ]]; then
        return 0
    fi
    if [[ -L "$norm_path" ]]; then
        record_warning "SAFETY" "Refusing symlinked user target: $norm_path"
        return 1
    fi

    # Walk every intermediate component strictly from user_home down to norm_path
    local rel="${norm_path#"$norm_home"/}"
    local cur="$norm_home"
    local seg=""
    while [[ -n "$rel" ]]; do
        if [[ "$rel" == */* ]]; then
            seg="${rel%%/*}"
            rel="${rel#*/}"
        else
            seg="$rel"
            rel=""
        fi
        cur="${cur}/${seg}"
        if [[ -L "$cur" ]]; then
            record_warning "SAFETY" "Symlink detected in user path component, refusing: $cur"
            return 1
        fi
    done

    # Confirm physical parent stays inside physical user_home (escape / mount defense)
    local phys_home=""
    local target_parent="${norm_path%/*}"
    local phys_parent=""
    phys_home=$(cd -P "$norm_home" 2>/dev/null && pwd -P) || phys_home=""
    phys_parent=$(cd -P "$target_parent" 2>/dev/null && pwd -P) || phys_parent=""
    if [[ -z "$phys_home" || -z "$phys_parent" ]]; then
        return 1
    fi
    if [[ "$phys_parent" != "$phys_home" && "$phys_parent" != "$phys_home/"* ]]; then
        record_warning "SAFETY" "User path escaped home directory after physical resolution: $norm_path"
        return 1
    fi

    # Verify target owner matches user_uid (allow current test UID under RMM_TEST_MODE=1)
    local target_uid=""
    target_uid=$(get_file_uid "$norm_path") || target_uid=""
    if [[ ! "$target_uid" =~ ^[0-9]+$ ]]; then
        log_warn "SAFETY" "Unable to verify owner UID for user path: $norm_path"
        return 1
    fi
    if [[ "${RMM_TEST_MODE:-0}" == "1" ]]; then
        local current_uid=""
        current_uid=$(id -u 2>/dev/null || echo "")
        if [[ "$target_uid" != "$user_uid" && ( -z "$current_uid" || "$target_uid" != "$current_uid" ) ]]; then
            log_warn "SAFETY" "Owner mismatch for $norm_path (expected $user_uid, got $target_uid)"
            return 1
        fi
    else
        if [[ "$target_uid" != "$user_uid" ]]; then
            log_warn "SAFETY" "Owner mismatch for $norm_path (expected $user_uid, got $target_uid)"
            return 1
        fi
    fi

    if is_sqlite_family_in_use "$norm_path" || _rmm_dir_has_sqlite_in_use "$norm_path"; then
        log_debug "SAFETY" "Skipping user path with active SQLite handle: $norm_path"
        return 1
    fi

    if path_has_open_handle "$norm_path"; then
        log_debug "SAFETY" "Skipping user path with open file handle: $norm_path"
        return 1
    fi

    local size_kb=0
    size_kb=$(get_path_size_kb "$norm_path")
    local size_human=""
    size_human=$(bytes_to_human_kb "$size_kb")

    if [[ "${CFG_DRY_RUN:-0}" == "1" ]]; then
        log_info "CLEAN" "[DRY-RUN] Would remove ${label}: ${norm_path} (${size_human})"
        record_reclaimed_kb "$category" "$size_kb" 1
        LAST_CLEAN_COUNT=1
        LAST_CLEAN_KB="$size_kb"
        return 0
    fi

    if [[ -L "$norm_path" ]]; then
        record_warning "SAFETY" "Refusing user target replaced with symlink before removal: $norm_path"
        return 1
    fi

    local rm_err=""
    local rm_rc=0
    rm_err=$(rm -rf -- "$norm_path" 2>&1) || rm_rc=$?
    if [[ $rm_rc -ne 0 ]]; then
        log_warn "CLEAN" "Failed to remove ${label} (${norm_path}): ${rm_err}"
        return 1
    fi

    log_info "CLEAN" "Removed ${label}: ${norm_path} (${size_human})"
    record_reclaimed_kb "$category" "$size_kb" 1
    LAST_CLEAN_COUNT=1
    LAST_CLEAN_KB="$size_kb"
    return 0
}

_rmm_entry_is_older_than() {
    local entry="${1:-}"
    local age_min="${2:-0}"
    local now_epoch="${3:-0}"

    [[ $age_min -gt 0 ]] || return 0

    local find_cmd="find"
    if [[ "${RMM_TEST_MODE:-0}" != "1" && -x /usr/bin/find ]]; then
        find_cmd="/usr/bin/find"
    fi

    local cutoff_epoch=$((now_epoch - age_min * 60))

    if [[ -d "$entry" ]]; then
        local recent_window="$age_min"
        if [[ $recent_window -gt 1 ]]; then
            recent_window=$((recent_window - 1))
        fi
        local recent=""
        recent=$("$find_cmd" -P "$entry" -mindepth 1 -mmin "-${recent_window}" -print 2>/dev/null | head -n 1 || true)
        if [[ -n "$recent" ]]; then
            return 1
        fi
        local any_child=""
        any_child=$("$find_cmd" -P "$entry" -mindepth 1 -print 2>/dev/null | head -n 1 || true)
        if [[ -n "$any_child" ]]; then
            # Non-empty directory with zero recent descendants -> stale
            return 0
        fi
        # Empty directory: evaluate its own mtime
    fi

    local mtime=0
    mtime=$(get_file_mtime "$entry") || mtime=0
    [[ "$mtime" =~ ^[0-9]+$ && $mtime -gt 0 ]] || return 1
    [[ $mtime -le $cutoff_epoch ]]
}

safe_find_delete_system() {
    local root_dir="${1:-}"
    local min_age_days="${2:-0}"
    local category="${3:-system}"
    local label="${4:-$root_dir}"
    local min_age_minutes="${5:-}"

    LAST_CLEAN_COUNT=0
    LAST_CLEAN_KB=0

    [[ -n "$root_dir" ]] || return 0
    if [[ -L "$root_dir" ]]; then
        record_warning "SAFETY" "Refusing symlinked system scan root: $root_dir"
        return 0
    fi
    [[ -d "$root_dir" ]] || return 0

    local age_min=0
    if [[ -n "$min_age_minutes" && "$min_age_minutes" =~ ^[0-9]+$ && $min_age_minutes -gt 0 ]]; then
        age_min="$((10#$min_age_minutes))"
    elif [[ "$min_age_days" =~ ^[0-9]+$ && $((10#$min_age_days)) -gt 0 ]]; then
        age_min=$((10#$min_age_days * 1440))
    fi

    local find_cmd="find"
    if [[ "${RMM_TEST_MODE:-0}" != "1" && -x /usr/bin/find ]]; then
        find_cmd="/usr/bin/find"
    fi

    local now_epoch=0
    now_epoch=$(get_epoch_seconds)
    local total_count=0
    local total_kb=0
    local entry=""

    while IFS= read -r -d '' entry; do
        if is_budget_exceeded; then
            log_warn "BUDGET" "Runtime budget exceeded during system cleanup scan (${label})"
            break
        fi
        [[ -S "$entry" || -p "$entry" ]] && continue
        [[ -L "$entry" ]] && continue
        is_protected_path "$entry" && continue
        if ! _rmm_entry_is_older_than "$entry" "$age_min" "$now_epoch"; then
            continue
        fi
        if safe_remove_system_path "$entry" "$category" "$label"; then
            total_count=$((total_count + LAST_CLEAN_COUNT))
            total_kb=$((total_kb + LAST_CLEAN_KB))
        fi
    done < <("$find_cmd" -P "$root_dir" -mindepth 1 -maxdepth 1 ! -type s ! -type p -print0 2>/dev/null)

    LAST_CLEAN_COUNT="$total_count"
    LAST_CLEAN_KB="$total_kb"
    return 0
}

safe_find_delete_user() {
    local root_dir="${1:-}"
    local user_home="${2:-}"
    local user_uid="${3:-}"
    local min_age_days="${4:-0}"
    local category="${5:-users}"
    local label="${6:-$root_dir}"

    LAST_CLEAN_COUNT=0
    LAST_CLEAN_KB=0

    [[ -n "$root_dir" && -n "$user_home" && -n "$user_uid" ]] || return 0
    if [[ -L "$root_dir" ]]; then
        record_warning "SAFETY" "Refusing symlinked user scan root: $root_dir"
        return 0
    fi
    [[ -d "$root_dir" ]] || return 0

    local age_min=0
    if [[ "$min_age_days" =~ ^[0-9]+$ && $((10#$min_age_days)) -gt 0 ]]; then
        age_min=$((10#$min_age_days * 1440))
    fi

    local find_cmd="find"
    if [[ "${RMM_TEST_MODE:-0}" != "1" && -x /usr/bin/find ]]; then
        find_cmd="/usr/bin/find"
    fi

    local now_epoch=0
    now_epoch=$(get_epoch_seconds)
    local total_count=0
    local total_kb=0
    local entry=""

    while IFS= read -r -d '' entry; do
        if is_budget_exceeded; then
            log_warn "BUDGET" "Runtime budget exceeded during user cleanup scan (${label})"
            break
        fi
        [[ -S "$entry" || -p "$entry" ]] && continue
        [[ -L "$entry" ]] && continue
        is_protected_path "$entry" && continue
        if ! _rmm_entry_is_older_than "$entry" "$age_min" "$now_epoch"; then
            continue
        fi
        if safe_remove_user_path "$entry" "$user_home" "$user_uid" "$category" "$label"; then
            total_count=$((total_count + LAST_CLEAN_COUNT))
            total_kb=$((total_kb + LAST_CLEAN_KB))
        fi
    done < <("$find_cmd" -P "$root_dir" -mindepth 1 -maxdepth 1 ! -type s ! -type p -print0 2>/dev/null)

    LAST_CLEAN_COUNT="$total_count"
    LAST_CLEAN_KB="$total_kb"
    return 0
}

run_as_user() {
    local username="${1:-}"
    local uid="${2:-}"
    local timeout_sec="${3:-30}"
    shift 3 || true
    [[ -n "$uid" && $# -gt 0 ]] || return 2

    if [[ "${RMM_TEST_MODE:-0}" != "1" ]]; then
        local current_uid=""
        current_uid=$(id -u 2>/dev/null || echo "")
        if [[ "$current_uid" == "$uid" ]]; then
            run_with_timeout "$timeout_sec" "$@"
            return $?
        fi
    else
        local mock_uid=""
        mock_uid=$(rmm_euid)
        if [[ "$mock_uid" != "0" && "$mock_uid" == "$uid" ]]; then
            run_with_timeout "$timeout_sec" "$@"
            return $?
        fi
    fi

    local sudo_cmd="sudo"
    if [[ "${RMM_TEST_MODE:-0}" != "1" && -x /usr/bin/sudo ]]; then
        sudo_cmd="/usr/bin/sudo"
    fi
    command -v "$sudo_cmd" >/dev/null 2>&1 || return 127

    run_with_timeout "$timeout_sec" "$sudo_cmd" -n -u "#${uid}" "$@"
}

# === MODULE: 40_clean_system.sh ===
# 40_clean_system.sh — System-level caches, logs, temp files, Rosetta/installers,
# and Time Machine backup/snapshot maintenance.
# Adapted from tw93/Mole (commit bc64b137) and poo rules for headless Datto RMM.
#
# Copyright (C) 2026 Datto RMM macOS Maintenance contributors
# SPDX-License-Identifier: GPL-3.0-or-later

# Return 0 if file/dir at $1 has mtime at least $2 days old, 1 otherwise.
_sys_is_older_than_days() {
    local target="${1:-}"
    local age_days="${2:-7}"
    [[ -n "$target" ]] || return 1
    [[ "$age_days" =~ ^[0-9]+$ ]] || age_days=7
    if [[ "$age_days" -eq 0 ]]; then
        return 0
    fi

    local mtime now
    mtime=$(get_file_mtime "$target" 2>/dev/null || echo 0)
    now=$(get_epoch_seconds 2>/dev/null || echo 0)
    [[ "$mtime" =~ ^[0-9]+$ && "$mtime" -gt 0 ]] || return 1
    [[ "$now" =~ ^[0-9]+$ && "$now" -ge "$mtime" ]] || return 1
    [[ $((now - mtime)) -ge $((age_days * 86400)) ]]
}

# Return 0 if file/dir at $1 has mtime at least $2 minutes old, 1 otherwise.
_sys_is_older_than_minutes() {
    local target="${1:-}"
    local age_min="${2:-60}"
    [[ -n "$target" ]] || return 1
    [[ "$age_min" =~ ^[0-9]+$ ]] || age_min=60
    if [[ "$age_min" -eq 0 ]]; then
        return 0
    fi

    local mtime now
    mtime=$(get_file_mtime "$target" 2>/dev/null || echo 0)
    now=$(get_epoch_seconds 2>/dev/null || echo 0)
    [[ "$mtime" =~ ^[0-9]+$ && "$mtime" -gt 0 ]] || return 1
    [[ "$now" =~ ^[0-9]+$ && "$now" -ge "$mtime" ]] || return 1
    [[ $((now - mtime)) -ge $((age_min * 60)) ]]
}

# Return 0 if directory $1 contains any regular file modified within $2 days.
_sys_dir_has_recent_file() {
    local dir="$1"
    local age_days="${2:-7}"
    [[ -d "$dir" && ! -L "$dir" ]] || return 1
    [[ "$age_days" =~ ^[0-9]+$ && "$age_days" -gt 0 ]] || return 1

    local recent_min=$((age_days * 1440))
    local recent=""
    recent=$(find -P "$dir" -maxdepth 5 -type f -mmin "-${recent_min}" -print 2>/dev/null | head -n 1 || true)
    [[ -n "$recent" ]]
}

# Clean a directory entry at $1 honoring age_days: remove whole dir if no recent
# files remain inside and dir/contents are aged; otherwise prune only aged files.
_sys_clean_aged_entry() {
    local entry="$1"
    local age_days="$2"
    local label="$3"

    [[ -e "$entry" && ! -L "$entry" ]] || return 0
    if is_protected_path "$entry"; then
        return 0
    fi

    if [[ -f "$entry" ]]; then
        if _sys_is_older_than_days "$entry" "$age_days"; then
            safe_remove_system_path "$entry" "system" "$label" || true
        fi
        return 0
    fi

    if [[ -d "$entry" ]]; then
        if [[ "$age_days" -le 0 ]]; then
            safe_remove_system_path "$entry" "system" "$label" || true
            return 0
        fi
        if ! _sys_dir_has_recent_file "$entry" "$age_days"; then
            local has_file=""
            has_file=$(find -P "$entry" -maxdepth 5 -type f -print 2>/dev/null | head -n 1 || true)
            if [[ -n "$has_file" ]] || _sys_is_older_than_days "$entry" "$age_days"; then
                safe_remove_system_path "$entry" "system" "$label" || true
            fi
        else
            safe_find_delete_system "$entry" "$age_days" "system" "$label" || true
        fi
    fi
}

_clean_system_caches() {
    if [[ "${CFG_CLEAN_SYSTEM_CACHES:-0}" != "1" ]]; then
        record_task_outcome SKIPPED "SYSTEM" "System cache cleanup disabled by profile/configuration"
        return 0
    fi

    local caches_dir
    caches_dir="$(rmm_path "/Library/Caches")"
    if [[ ! -d "$caches_dir" || -L "$caches_dir" ]]; then
        record_task_outcome UNCHANGED "SYSTEM" "No /Library/Caches directory present"
        return 0
    fi

    local age_days="${CFG_CLEAN_SYSTEM_CACHE_AGE_DAYS:-14}"
    local before_items="${STAT_ITEMS_REMOVED:-0}"
    local before_kb="${RECLAIMED_SYSTEM_KB:-0}"
    local entry

    while IFS= read -r -d '' entry; do
        if is_budget_exceeded; then
            record_warning "SYSTEM" "Runtime budget exceeded during system cache cleanup"
            break
        fi
        [[ -e "$entry" && ! -L "$entry" ]] || continue
        if is_protected_path "$entry"; then
            continue
        fi
        _sys_clean_aged_entry "$entry" "$age_days" "System cache"
    done < <(find -P "$caches_dir" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)

    local delta_items=$(( ${STAT_ITEMS_REMOVED:-0} - before_items ))
    local delta_kb=$(( ${RECLAIMED_SYSTEM_KB:-0} - before_kb ))
    if [[ $delta_items -gt 0 || $delta_kb -gt 0 ]]; then
        record_task_outcome APPLIED "SYSTEM" "System caches (${delta_items} item(s), $(bytes_to_human_kb "$delta_kb"))"
    else
        record_task_outcome UNCHANGED "SYSTEM" "No eligible system caches older than ${age_days}d"
    fi
}

_clean_system_logs() {
    local age_days="${CFG_MIN_AGE_DAYS:-7}"
    local before_items="${STAT_ITEMS_REMOVED:-0}"
    local before_kb="${RECLAIMED_SYSTEM_KB:-0}"

    local diag_dir
    diag_dir="$(rmm_path "/Library/Logs/DiagnosticReports")"
    if [[ -d "$diag_dir" && ! -L "$diag_dir" ]]; then
        local diag_entry
        while IFS= read -r -d '' diag_entry; do
            is_budget_exceeded && break
            [[ -e "$diag_entry" && ! -L "$diag_entry" ]] || continue
            _sys_clean_aged_entry "$diag_entry" "$age_days" "System diagnostic report"
        done < <(find -P "$diag_dir" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
    fi

    local logs_dir
    logs_dir="$(rmm_path "/Library/Logs")"
    if [[ -d "$logs_dir" && ! -L "$logs_dir" ]]; then
        local log_entry base base_lower
        while IFS= read -r -d '' log_entry; do
            if is_budget_exceeded; then
                record_warning "SYSTEM" "Runtime budget exceeded during system log cleanup"
                break
            fi
            [[ -e "$log_entry" && ! -L "$log_entry" ]] || continue
            base="${log_entry##*/}"
            base_lower=$(to_lower "$base")
            case "$base_lower" in
                diagnosticreports | dattormm-macmaintenance | com.apple.* | install*.log)
                    continue
                    ;;
            esac
            if is_protected_path "$log_entry"; then
                continue
            fi
            if [[ -f "$log_entry" ]]; then
                if _sys_is_older_than_days "$log_entry" "$age_days"; then
                    safe_remove_system_path "$log_entry" "system" "System log" || true
                fi
            elif [[ -d "$log_entry" ]]; then
                local subfile subbase sub_lower
                while IFS= read -r -d '' subfile; do
                    is_budget_exceeded && break
                    [[ -f "$subfile" && ! -L "$subfile" ]] || continue
                    subbase="${subfile##*/}"
                    sub_lower=$(to_lower "$subbase")
                    case "$sub_lower" in
                        install*.log) continue ;;
                    esac
                    if is_protected_path "$subfile"; then
                        continue
                    fi
                    if _sys_is_older_than_days "$subfile" "$age_days"; then
                        safe_remove_system_path "$subfile" "system" "System log" || true
                    fi
                done < <(find -P "$log_entry" -maxdepth 4 -type f -print0 2>/dev/null)
            fi
        done < <(find -P "$logs_dir" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
    fi

    local asl_dir
    asl_dir="$(rmm_path "/private/var/log/asl")"
    if [[ -d "$asl_dir" && ! -L "$asl_dir" ]] && ! is_budget_exceeded; then
        local asl_file
        while IFS= read -r -d '' asl_file; do
            is_budget_exceeded && break
            [[ -f "$asl_file" && ! -L "$asl_file" ]] || continue
            if is_protected_path "$asl_file"; then
                continue
            fi
            if _sys_is_older_than_days "$asl_file" "$age_days"; then
                safe_remove_system_path "$asl_file" "system" "ASL system log" || true
            fi
        done < <(find -P "$asl_dir" -maxdepth 1 -type f -name "*.asl" -print0 2>/dev/null)
    fi

    # Never touch /private/var/db/powerlog (active PowerLog protected by is_protected_path).
    local delta_items=$(( ${STAT_ITEMS_REMOVED:-0} - before_items ))
    local delta_kb=$(( ${RECLAIMED_SYSTEM_KB:-0} - before_kb ))
    if [[ $delta_items -gt 0 || $delta_kb -gt 0 ]]; then
        record_task_outcome APPLIED "SYSTEM" "System logs (${delta_items} item(s), $(bytes_to_human_kb "$delta_kb"))"
    else
        record_task_outcome UNCHANGED "SYSTEM" "No eligible system logs older than ${age_days}d"
    fi
}

_clean_system_temp_and_idleassetsd() {
    local age_days="${CFG_MIN_AGE_DAYS:-7}"
    local before_items="${STAT_ITEMS_REMOVED:-0}"
    local before_kb="${RECLAIMED_SYSTEM_KB:-0}"

    local tmp_root tmp_mode tmp_writable entry base sock_hit
    for tmp_root in "$(rmm_path "/private/tmp")" "$(rmm_path "/private/var/tmp")"; do
        [[ -d "$tmp_root" && ! -L "$tmp_root" ]] || continue
        tmp_writable=0
        tmp_mode=$(get_file_mode "$tmp_root" 2>/dev/null || echo "")
        if [[ "$tmp_mode" =~ ^[0-7]+$ ]] && (((8#$tmp_mode & 0022) != 0)); then
            tmp_writable=1
        fi
        while IFS= read -r -d '' entry; do
            if is_budget_exceeded; then
                record_warning "SYSTEM" "Runtime budget exceeded during system temp cleanup"
                break
            fi
            [[ -e "$entry" && ! -L "$entry" ]] || continue
            [[ ! -S "$entry" && ! -p "$entry" && ! -b "$entry" && ! -c "$entry" ]] || continue
            base="${entry##*/}"
            case "$base" in
                .|..|TemporaryItems|.DS_Store|com.apple.*|*datto*|*centrastage*)
                    continue
                    ;;
            esac
            if is_protected_path "$entry"; then
                continue
            fi
            if [[ -d "$entry" ]]; then
                # Under 1777 world-writable sticky /tmp, refuse directory rm -rf
                # to prevent TOCTOU swaps and avoid spurious safety warnings.
                [[ $tmp_writable -eq 0 ]] || continue
                sock_hit=$(find -P "$entry" -maxdepth 4 -type s -print 2>/dev/null | head -n 1 || true)
                [[ -z "$sock_hit" ]] || continue
                _sys_clean_aged_entry "$entry" "$age_days" "System temp"
            elif [[ -f "$entry" ]]; then
                if _sys_is_older_than_days "$entry" "$age_days"; then
                    safe_remove_system_path "$entry" "system" "System temp" || true
                fi
            fi
        done < <(find -P "$tmp_root" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
    done

    # Stale aborted idleassetsd aerial/wallpaper downloads untouched > 60 minutes (#1994).
    local idle_customer
    idle_customer="$(rmm_path "/Library/Application Support/com.apple.idleassetsd/Customer")"
    if [[ -d "$idle_customer" && ! -L "$idle_customer" ]] && ! is_budget_exceeded; then
        local idle_tmp
        while IFS= read -r -d '' idle_tmp; do
            is_budget_exceeded && break
            [[ -f "$idle_tmp" && ! -L "$idle_tmp" ]] || continue
            if _sys_is_older_than_minutes "$idle_tmp" 60; then
                safe_remove_system_path "$idle_tmp" "system" "Stale idleassetsd download" || true
            fi
        done < <(find -P "$idle_customer" -maxdepth 4 -type f \( -path "*/tmp/*.tmp" -o -name "CFNetworkDownload_*.tmp" \) -print0 2>/dev/null)
    fi

    local var_folders
    var_folders="$(rmm_path "/private/var/folders")"
    if [[ -d "$var_folders" && ! -L "$var_folders" ]] && ! is_budget_exceeded; then
        local idle_dir idle_uid cf_tmp
        while IFS= read -r -d '' idle_dir; do
            is_budget_exceeded && break
            [[ -d "$idle_dir" && ! -L "$idle_dir" ]] || continue
            idle_uid=$(get_file_uid "$idle_dir" 2>/dev/null || echo "")
            [[ "$idle_uid" =~ ^[0-9]+$ ]] || continue
            while IFS= read -r -d '' cf_tmp; do
                is_budget_exceeded && break
                [[ -f "$cf_tmp" && ! -L "$cf_tmp" ]] || continue
                if _sys_is_older_than_minutes "$cf_tmp" 60; then
                    safe_remove_user_path "$cf_tmp" "$idle_dir" "$idle_uid" "system" "Stale idleassetsd download" || true
                fi
            done < <(find -P "$idle_dir" -maxdepth 3 -type f -name "CFNetworkDownload_*.tmp" -print0 2>/dev/null)
        done < <(find -P "$var_folders" -maxdepth 5 -type d -name "com.apple.idleassetsd" -path "*/T/*" -print0 2>/dev/null)
    fi

    local delta_items=$(( ${STAT_ITEMS_REMOVED:-0} - before_items ))
    local delta_kb=$(( ${RECLAIMED_SYSTEM_KB:-0} - before_kb ))
    if [[ $delta_items -gt 0 || $delta_kb -gt 0 ]]; then
        record_task_outcome APPLIED "SYSTEM" "System temp & stale downloads (${delta_items} item(s), $(bytes_to_human_kb "$delta_kb"))"
    else
        record_task_outcome UNCHANGED "SYSTEM" "No eligible system temp files found"
    fi
}

_clean_rosetta_update_bundle() {
    if [[ "${CFG_CLEAN_ROSETTA_BUNDLE:-0}" != "1" ]]; then
        record_task_outcome SKIPPED "SYSTEM" "Rosetta bundle cleanup disabled by profile"
        return 0
    fi
    if [[ "${HOST_ARCH_HW:-}" != "arm64" ]]; then
        record_task_outcome SKIPPED "SYSTEM" "Rosetta bundle cleanup skipped (non-ARM64 host)"
        return 0
    fi
    if [[ "${HOST_SWUPDATE_ACTIVE:-0}" -eq 0 ]]; then
        record_task_outcome SKIPPED "SYSTEM" "Rosetta bundle cleanup skipped (Software Update active)"
        return 0
    fi

    local rosetta_bundle
    rosetta_bundle="$(rmm_path "/Library/Apple/usr/share/rosetta/rosetta_update_bundle")"
    if [[ ! -e "$rosetta_bundle" || -L "$rosetta_bundle" ]]; then
        record_task_outcome UNCHANGED "SYSTEM" "No Rosetta update bundle present"
        return 0
    fi

    local before_items="${STAT_ITEMS_REMOVED:-0}"
    safe_remove_system_path "$rosetta_bundle" "system" "Rosetta 2 update bundle" || true
    if [[ "${STAT_ITEMS_REMOVED:-0}" -gt "$before_items" ]]; then
        record_task_outcome APPLIED "SYSTEM" "Cleaned Rosetta 2 update bundle"
    else
        record_task_outcome UNCHANGED "SYSTEM" "Rosetta 2 update bundle kept"
    fi
}

_software_update_pending_updates() {
    local su_plist
    su_plist="$(rmm_path "/Library/Preferences/com.apple.SoftwareUpdate.plist")"
    [[ -f "$su_plist" ]] || return 1
    command -v plutil >/dev/null 2>&1 || return 1

    local rec="" rc=0
    rec=$(run_with_timeout 5 plutil -extract RecommendedUpdates json -o - "$su_plist" 2>/dev/null) || rc=$?
    if [[ $rc -ne 0 ]]; then
        return 1
    fi
    rec=$(printf '%s' "$rec" | tr -d '[:space:]')
    [[ -n "$rec" && "$rec" != "[]" ]]
}

_clean_macos_installers() {
    if [[ "${CFG_CLEAN_MACOS_INSTALLERS:-0}" != "1" ]]; then
        record_task_outcome SKIPPED "SYSTEM" "macOS installer cleanup not enabled (cleanMacOsInstallers=false)"
        return 0
    fi
    if [[ "${HOST_SWUPDATE_ACTIVE:-0}" -eq 0 ]]; then
        record_task_outcome SKIPPED "SYSTEM" "macOS installer cleanup skipped (Software Update active)"
        return 0
    fi
    if process_is_running "InstallAssistant"; then
        record_task_outcome SKIPPED "SYSTEM" "macOS installer cleanup skipped (InstallAssistant running)"
        return 0
    fi
    if _software_update_pending_updates; then
        record_task_outcome SKIPPED "SYSTEM" "macOS installer cleanup skipped (pending RecommendedUpdates)"
        return 0
    fi

    local before_items="${STAT_ITEMS_REMOVED:-0}"
    local before_kb="${RECLAIMED_SYSTEM_KB:-0}"
    local age_days="${CFG_MIN_AGE_DAYS:-7}"

    local apps_dir
    apps_dir="$(rmm_path "/Applications")"
    if [[ -d "$apps_dir" && ! -L "$apps_dir" ]]; then
        local installer_app app_name
        while IFS= read -r -d '' installer_app; do
            is_budget_exceeded && break
            [[ -d "$installer_app" && ! -L "$installer_app" ]] || continue
            app_name="${installer_app##*/}"
            if process_is_running "$app_name"; then
                log_info "SYSTEM" "Keeping active installer: ${app_name}"
                continue
            fi
            if _sys_dir_has_recent_file "$installer_app" "$age_days"; then
                log_info "SYSTEM" "Keeping recent macOS installer (<${age_days}d): ${app_name}"
                continue
            fi
            safe_remove_system_path "$installer_app" "system" "macOS installer (${app_name})" || true
        done < <(find -P "$apps_dir" -mindepth 1 -maxdepth 1 -type d -name "Install macOS*.app" -print0 2>/dev/null)
    fi

    local install_data
    install_data="$(rmm_path "/macOS Install Data")"
    if [[ -d "$install_data" && ! -L "$install_data" ]] && ! is_budget_exceeded; then
        if ! _sys_dir_has_recent_file "$install_data" "$age_days"; then
            local has_data_file=""
            has_data_file=$(find -P "$install_data" -maxdepth 4 -type f -print 2>/dev/null | head -n 1 || true)
            if [[ -n "$has_data_file" ]] || _sys_is_older_than_days "$install_data" "$age_days"; then
                safe_remove_system_path "$install_data" "system" "macOS Install Data" || true
            fi
        fi
    fi

    local delta_items=$(( ${STAT_ITEMS_REMOVED:-0} - before_items ))
    local delta_kb=$(( ${RECLAIMED_SYSTEM_KB:-0} - before_kb ))
    if [[ $delta_items -gt 0 || $delta_kb -gt 0 ]]; then
        record_task_outcome APPLIED "SYSTEM" "macOS installers (${delta_items} item(s), $(bytes_to_human_kb "$delta_kb"))"
    else
        record_task_outcome UNCHANGED "SYSTEM" "No idle/aged macOS installers found"
    fi
}

_clean_failed_timemachine_backups() {
    if [[ "${CFG_PROFILE:-}" != "deep" ]]; then
        return 0
    fi
    if [[ "${HOST_TM_RUNNING:-0}" -eq 0 ]]; then
        record_task_outcome SKIPPED "TIMEMACHINE" "Skipped failed Time Machine backup scan (backup running)"
        return 0
    fi
    if [[ "${HOST_NETWORK_VOL_MOUNTED:-0}" -eq 0 ]]; then
        record_task_outcome SKIPPED "TIMEMACHINE" "Skipped failed Time Machine backup scan (network volume mounted)"
        return 0
    fi
    if ! command -v tmutil >/dev/null 2>&1; then
        record_task_outcome UNAVAILABLE "TIMEMACHINE" "tmutil command not found"
        return 0
    fi

    local vols_dir
    vols_dir="$(rmm_path "/Volumes")"
    [[ -d "$vols_dir" && ! -L "$vols_dir" ]] || return 0

    local min_age_sec=$((48 * 3600))
    local now_epoch
    now_epoch=$(get_epoch_seconds 2>/dev/null || echo 0)
    local cleaned=0

    local vol vol_name search_root candidate mtime size_kb del_rc
    for vol in "$vols_dir"/*; do
        is_budget_exceeded && break
        [[ -d "$vol" && ! -L "$vol" ]] || continue
        vol_name="${vol##*/}"
        [[ "$vol_name" != "MacintoshHD" ]] || continue

        for search_root in "$vol/Backups.backupdb" "$vol/.MobileBackups"; do
            [[ -d "$search_root" && ! -L "$search_root" ]] || continue
            while IFS= read -r -d '' candidate; do
                is_budget_exceeded && break
                [[ -d "$candidate" && ! -L "$candidate" ]] || continue
                mtime=$(get_file_mtime "$candidate" 2>/dev/null || echo 0)
                [[ "$mtime" =~ ^[0-9]+$ && "$mtime" -gt 0 && "$now_epoch" =~ ^[0-9]+$ && "$now_epoch" -ge "$mtime" ]] || continue
                [[ $((now_epoch - mtime)) -ge $min_age_sec ]] || continue

                if is_protected_path "$candidate"; then
                    continue
                fi
                size_kb=$(get_path_size_kb "$candidate" 2>/dev/null || echo 0)
                [[ "$size_kb" =~ ^[0-9]+$ ]] || size_kb=0

                if [[ "${CFG_DRY_RUN:-0}" == "1" ]]; then
                    log_info "TIMEMACHINE" "[DRY-RUN] Would delete stale incomplete TM backup: $(rmm_strip_test_root "$candidate") ($(bytes_to_human_kb "$size_kb"))"
                    record_reclaimed_kb "system" "$size_kb" 1
                    cleaned=$((cleaned + 1))
                    continue
                fi

                # Re-verify TM is idle immediately before tmutil delete.
                if is_time_machine_running 2>/dev/null; then
                    log_warn "TIMEMACHINE" "Time Machine started; aborting incomplete backup cleanup"
                    break 2
                fi

                del_rc=0
                run_with_timeout 120 tmutil delete "$candidate" >/dev/null 2>&1 || del_rc=$?
                if [[ $del_rc -eq 0 ]]; then
                    log_info "TIMEMACHINE" "Deleted stale incomplete TM backup: $(rmm_strip_test_root "$candidate") ($(bytes_to_human_kb "$size_kb"))"
                    record_reclaimed_kb "system" "$size_kb" 1
                    cleaned=$((cleaned + 1))
                else
                    record_warning "TIMEMACHINE" "tmutil delete failed for $(rmm_strip_test_root "$candidate") (exit=${del_rc})"
                fi
            done < <(find -P "$search_root" -maxdepth 3 -type d \( -name "*.inProgress" -o -name "*.inprogress" -o -name "*.interrupted" \) -print0 2>/dev/null)
        done
    done

    if [[ $cleaned -gt 0 ]]; then
        record_task_outcome APPLIED "TIMEMACHINE" "Cleaned ${cleaned} stale incomplete Time Machine backup(s)"
    else
        record_task_outcome UNCHANGED "TIMEMACHINE" "No stale incomplete local Time Machine backups found"
    fi
}

_manage_local_apfs_snapshots() {
    if [[ "${HOST_NETWORK_VOL_MOUNTED:-0}" -eq 0 ]]; then
        record_task_outcome SKIPPED "SNAPSHOTS" "Skipped tmutil while network volume is mounted"
        return 0
    fi

    if ! command -v tmutil >/dev/null 2>&1; then
        record_task_outcome UNAVAILABLE "SNAPSHOTS" "tmutil command not found"
        return 0
    fi

    local snap_out="" snap_rc=0
    snap_out=$(run_with_timeout 20 tmutil listlocalsnapshotdates / 2>/dev/null) || snap_rc=$?
    if [[ $snap_rc -ne 0 ]]; then
        log_info "SNAPSHOTS" "tmutil listlocalsnapshotdates returned exit=${snap_rc}; skipping snapshot thinning"
        record_task_outcome UNAVAILABLE "SNAPSHOTS" "Unable to list local snapshots (exit=${snap_rc})"
        return 0
    fi

    local date_re='^[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}$'
    local snap_count=0
    local line=""
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        line="${line#"${line%%[![:space:]]*}"}"
        line="${line%"${line##*[![:space:]]}"}"
        if [[ "$line" =~ $date_re ]]; then
            snap_count=$((snap_count + 1))
        fi
    done <<< "$snap_out"

    if [[ $snap_count -eq 0 ]]; then
        record_task_outcome UNCHANGED "SNAPSHOTS" "0 local Time Machine snapshots present"
        return 0
    fi

    log_info "SNAPSHOTS" "Found ${snap_count} local Time Machine APFS snapshot(s)"

    if [[ "${CFG_THIN_SNAPSHOTS:-0}" != "1" ]]; then
        record_task_outcome UNCHANGED "SNAPSHOTS" "Found ${snap_count} local snapshot(s) (thinning disabled by profile/config)"
        return 0
    fi

    if [[ "${HOST_TM_RUNNING:-0}" -eq 0 ]]; then
        record_task_outcome SKIPPED "SNAPSHOTS" "Found ${snap_count} snapshot(s); skipped thinning while Time Machine is running"
        return 0
    fi

    local target_gb="${CFG_SNAPSHOT_TARGET_GB:-10}"
    [[ "$target_gb" =~ ^[0-9]+$ && "$target_gb" -ge 1 ]] || target_gb=10
    local target_bytes=$((target_gb * 1000000000))

    if [[ "${CFG_DRY_RUN:-0}" == "1" ]]; then
        log_info "SNAPSHOTS" "[DRY-RUN] Would run: tmutil thinlocalsnapshots / ${target_bytes} 2 (${snap_count} snapshot(s) present)"
        record_task_outcome APPLIED "SNAPSHOTS" "[DRY-RUN] Found ${snap_count} snapshot(s); would thin targeting ${target_gb} GB"
        return 0
    fi

    local thin_rc=0
    run_with_timeout 120 tmutil thinlocalsnapshots / "$target_bytes" 2 >/dev/null 2>&1 || thin_rc=$?
    if [[ $thin_rc -eq 0 ]]; then
        record_task_outcome APPLIED "SNAPSHOTS" "Thinned local snapshots (${snap_count} present before thin; target ${target_gb} GB)"
    elif [[ $thin_rc -eq 124 ]]; then
        record_warning "SNAPSHOTS" "tmutil thinlocalsnapshots timed out after 120s"
        record_task_outcome FAILED "SNAPSHOTS" "Snapshot thinning timed out"
    else
        record_warning "SNAPSHOTS" "tmutil thinlocalsnapshots failed (exit=${thin_rc})"
        record_task_outcome FAILED "SNAPSHOTS" "Snapshot thinning failed (exit=${thin_rc})"
    fi
}

run_system_cleanup() {
    log_info "SYSTEM" "Starting system-level cleanup (profile=${CFG_PROFILE_LABEL:-${CFG_PROFILE:-unknown}}, dry_run=${CFG_DRY_RUN:-0})"

    if is_budget_exceeded; then
        record_warning "SYSTEM" "Runtime budget exceeded before system cleanup; skipping"
        return 0
    fi

    _clean_system_caches
    is_budget_exceeded || _clean_system_logs
    is_budget_exceeded || _clean_system_temp_and_idleassetsd
    is_budget_exceeded || _clean_rosetta_update_bundle
    is_budget_exceeded || _clean_macos_installers
    is_budget_exceeded || _clean_failed_timemachine_backups
    is_budget_exceeded || _manage_local_apfs_snapshots
}

# === MODULE: 50_clean_users_and_apps.sh ===
# 50_clean_users_and_apps.sh — Multi-user discovery, user cache/log/trash cleanup,
# browser caches, GUI application caches, and FDA-gated container cleanup.
# Adapted from tw93/Mole (commit bc64b137) and poo rules for headless Datto RMM.
#
# Copyright (C) 2026 Datto RMM macOS Maintenance contributors
# SPDX-License-Identifier: GPL-3.0-or-later

if [[ -z "${_RMM_50_LOADED:-}" ]]; then
    _RMM_50_LOADED=1
    TARGET_USER_LIST=()
fi

# Map a raw home directory from dscl into RMM_TEST_ROOT when in test mode,
# staying idempotent if the path is already rooted under RMM_TEST_ROOT.
_map_user_home() {
    local raw_home="${1:-}"
    [[ -n "$raw_home" && "$raw_home" == /* ]] || return 1
    if [[ "${RMM_TEST_MODE:-0}" == "1" && -n "${RMM_TEST_ROOT:-}" ]]; then
        local test_root="${RMM_TEST_ROOT%/}"
        if [[ "$raw_home" == "$test_root" || "$raw_home" == "$test_root"/* ]]; then
            printf '%s\n' "$raw_home"
            return 0
        fi
    fi
    rmm_path "$raw_home"
}

_dscl_lookup_uid() {
    local uname="$1"
    local uid=""
    uid=$(dscl . -list /Users UniqueID 2>/dev/null | awk -v target="$uname" '$1 == target { print $2; exit }' || true)
    if [[ -z "$uid" ]]; then
        uid=$(dscl . -read "/Users/$uname" UniqueID 2>/dev/null | awk '/^UniqueID:/ { print $2; exit }' || true)
    fi
    printf '%s\n' "$uid"
}

_dscl_lookup_home() {
    local uname="$1"
    dscl . -read "/Users/$uname" NFSHomeDirectory 2>/dev/null | sed -n 's/^NFSHomeDirectory:[[:space:]]*//p' | head -n 1 || true
}

_add_target_user_if_valid() {
    local uname="${1:-}"
    local uid="${2:-}"
    local raw_home="${3:-}"

    case "$uname" in
        "" | _* | root | daemon | nobody | loginwindow) return 0 ;;
    esac
    [[ "$uid" =~ ^[0-9]+$ && "$uid" -ge 500 ]] || return 0
    [[ -n "$raw_home" && "$raw_home" != "/var/empty" && "$raw_home" != "/dev/null" ]] || return 0

    local mapped_home=""
    mapped_home=$(_map_user_home "$raw_home") || return 0
    if [[ ! -d "$mapped_home" || -L "$mapped_home" ]]; then
        log_debug "USERS" "Skipping user ${uname}: home directory missing or symlink (${mapped_home})"
        return 0
    fi

    if [[ ${#TARGET_USER_LIST[@]} -gt 0 ]]; then
        local existing
        for existing in "${TARGET_USER_LIST[@]}"; do
            [[ "${existing%%:*}" == "$uname" ]] && return 0
        done
    fi

    TARGET_USER_LIST[${#TARGET_USER_LIST[@]}]="${uname}:${uid}:${mapped_home}"
}

enumerate_target_users() {
    TARGET_USER_LIST=()

    local spec="${CFG_TARGET_USERS:-ALL}"
    local spec_lower=""
    spec_lower=$(to_lower "$spec")

    if [[ "$spec_lower" == "none" ]]; then
        log_info "USERS" "targetUsers=NONE; skipping per-user cleanup"
        return 0
    fi

    if ! command -v dscl >/dev/null 2>&1; then
        record_warning "USERS" "dscl command unavailable; cannot enumerate local users"
        return 0
    fi

    if [[ "$spec_lower" == "console" ]]; then
        local console_dev
        console_dev="$(rmm_path "/dev/console")"
        local console_user=""
        console_user=$(stat -f%Su "$console_dev" 2>/dev/null || true)
        console_user="${console_user#"${console_user%%[![:space:]]*}"}"
        console_user="${console_user%"${console_user##*[![:space:]]}"}"
        case "$console_user" in
            "" | root | loginwindow | _mbsetupuser | _* | nobody)
                log_info "USERS" "No active interactive console user (console='${console_user:-none}')"
                return 0
                ;;
        esac
        local c_uid c_home
        c_uid=$(_dscl_lookup_uid "$console_user")
        c_home=$(_dscl_lookup_home "$console_user")
        _add_target_user_if_valid "$console_user" "$c_uid" "$c_home"
        return 0
    fi

    if [[ "$spec_lower" == "all" ]]; then
        local dscl_out="" line uname uid uhome
        dscl_out=$(dscl . -list /Users UniqueID 2>/dev/null || true)
        while IFS= read -r line || [[ -n "$line" ]]; do
            [[ -n "$line" ]] || continue
            read -r uname uid <<< "$line" || continue
            case "$uname" in
                "" | _* | root | daemon | nobody) continue ;;
            esac
            [[ "$uid" =~ ^[0-9]+$ && "$uid" -ge 500 ]] || continue
            uhome=$(_dscl_lookup_home "$uname")
            _add_target_user_if_valid "$uname" "$uid" "$uhome"
        done <<< "$dscl_out"
        return 0
    fi

    # Comma-separated explicit username list.
    local old_ifs="$IFS"
    local -a req_users=()
    IFS=',' read -r -a req_users <<< "$spec"
    IFS="$old_ifs"
    if [[ ${#req_users[@]} -gt 0 ]]; then
        local req_u u_uid u_home
        for req_u in "${req_users[@]}"; do
            req_u="${req_u#"${req_u%%[![:space:]]*}"}"
            req_u="${req_u%"${req_u##*[![:space:]]}"}"
            [[ -n "$req_u" ]] || continue
            [[ "$req_u" =~ ^[A-Za-z0-9._-]+$ ]] || continue
            u_uid=$(_dscl_lookup_uid "$req_u")
            u_home=$(_dscl_lookup_home "$req_u")
            _add_target_user_if_valid "$req_u" "$u_uid" "$u_home"
        done
    fi
}

# Verify every path segment between $1 (uhome) and $2 (target_dir) is a physical non-symlink dir.
_user_dir_is_physical() {
    local uhome="${1%/}"
    local target="${2%/}"
    [[ -n "$uhome" && -n "$target" ]] || return 1
    case "$target" in
        "$uhome"/*) ;;
        *) return 1 ;;
    esac
    local rel="${target#"$uhome"/}"
    local probe="$uhome"
    local old_ifs="$IFS"
    local -a parts=()
    IFS='/' read -r -a parts <<< "$rel"
    IFS="$old_ifs"
    [[ ${#parts[@]} -gt 0 ]] || return 1
    local part
    for part in "${parts[@]}"; do
        [[ -n "$part" && "$part" != "." && "$part" != ".." ]] || return 1
        probe="${probe}/${part}"
        [[ -d "$probe" && ! -L "$probe" ]] || return 1
    done
    return 0
}

# Clean direct children of a physical user directory $3 under $1 (uhome).
# Optional $6 = age_days (default 0).
_user_clean_dir_children() {
    local uhome="$1"
    local uid="$2"
    local dir="$3"
    local category="$4"
    local label="$5"
    local age_days="${6:-0}"

    _user_dir_is_physical "$uhome" "$dir" || return 0

    local entry
    while IFS= read -r -d '' entry; do
        is_budget_exceeded && break
        [[ -e "$entry" && ! -L "$entry" ]] || continue
        if [[ "$age_days" -gt 0 ]]; then
            if [[ -f "$entry" ]]; then
                _sys_is_older_than_days "$entry" "$age_days" || continue
                safe_remove_user_path "$entry" "$uhome" "$uid" "$category" "$label" || true
            elif [[ -d "$entry" ]]; then
                if ! _sys_dir_has_recent_file "$entry" "$age_days"; then
                    local has_f=""
                    has_f=$(find -P "$entry" -maxdepth 5 -type f -print 2>/dev/null | head -n 1 || true)
                    if [[ -n "$has_f" ]] || _sys_is_older_than_days "$entry" "$age_days"; then
                        safe_remove_user_path "$entry" "$uhome" "$uid" "$category" "$label" || true
                    fi
                else
                    safe_find_delete_user "$entry" "$uhome" "$uid" "$age_days" "$category" "$label" || true
                fi
            fi
        else
            safe_remove_user_path "$entry" "$uhome" "$uid" "$category" "$label" || true
        fi
    done < <(find -P "$dir" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
}

_user_clean_safe_baseline() {
    local uname="$1" uid="$2" uhome="$3"
    local age_days="${CFG_MIN_AGE_DAYS:-7}"

    # User logs under ~/Library/Logs (preserve DiagnosticReports, CoreSimulator, JetBrains, Zed, Claude, com.apple.*)
    local ulogs="$uhome/Library/Logs"
    if _user_dir_is_physical "$uhome" "$ulogs"; then
        local entry base base_lower
        while IFS= read -r -d '' entry; do
            is_budget_exceeded && break
            [[ -e "$entry" && ! -L "$entry" ]] || continue
            base="${entry##*/}"
            base_lower=$(to_lower "$base")
            case "$base_lower" in
                diagnosticreports | coresimulator | jetbrains | zed | claude | com.apple.*)
                    continue
                    ;;
            esac
            if [[ -f "$entry" ]]; then
                _sys_is_older_than_days "$entry" "$age_days" || continue
                safe_remove_user_path "$entry" "$uhome" "$uid" "users" "User log (${uname})" || true
            elif [[ -d "$entry" ]]; then
                if ! _sys_dir_has_recent_file "$entry" "$age_days"; then
                    local has_f=""
                    has_f=$(find -P "$entry" -maxdepth 4 -type f -print 2>/dev/null | head -n 1 || true)
                    if [[ -n "$has_f" ]] || _sys_is_older_than_days "$entry" "$age_days"; then
                        safe_remove_user_path "$entry" "$uhome" "$uid" "users" "User log dir (${uname})" || true
                    fi
                else
                    safe_find_delete_user "$entry" "$uhome" "$uid" "$age_days" "users" "User log (${uname})" || true
                fi
            fi
        done < <(find -P "$ulogs" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
    fi

    _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Logs/DiagnosticReports" "users" "User diagnostic report" "$age_days"
    _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/DiagnosticReports" "users" "User diagnostic report" "$age_days"

    # QuickLook thumbnail cache (children only)
    _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/com.apple.QuickLook.thumbnailcache" "users" "QuickLook thumbnail cache" 0

    # Safe shell metadata residue (never touch live .zsh_history, .bash_history, .zshrc, .ssh)
    local res_file
    while IFS= read -r -d '' res_file; do
        is_budget_exceeded && break
        [[ -e "$res_file" && ! -L "$res_file" ]] || continue
        safe_remove_user_path "$res_file" "$uhome" "$uid" "users" "Shell residue" || true
    done < <(find -P "$uhome" -mindepth 1 -maxdepth 1 \( \
        -name ".zcompdump*" -o \
        -name ".zsh_history.bak*" -o \
        -name ".bash_history.bak*" -o \
        -name ".lesshst" -o \
        -name ".viminfo.tmp" \
    \) -print0 2>/dev/null)
}

_user_cache_name_is_excluded_from_generic_sweep() {
    local lower_name="$1"
    case "$lower_name" in
        # Apple & system services (never blind-wipe com.apple.*)
        com.apple.* | cloudkit* | familycircle* | geoservices | passkit | gamekit | animoji) return 0 ;;
        # Browsers (owned by browser section)
        google | firefox | mozilla | microsoft\ edge | com.microsoft.edgemac* | bravesoftware | arc | \
        company.thebrowser.* | com.vivaldi.* | vivaldi | com.operasoftware.* | chromium | zen | comet | com.kagi.kagimacos)
            return 0 ;;
        # Known GUI apps (owned by app-caches section)
        com.tinyspeck.slackmacgap | slack | com.microsoft.teams* | us.zoom.xos | com.hnc.discord* | \
        com.spotify.client | com.figma.* | notion.id | com.microsoft.vscode* | com.todesktop.* | cursor | \
        com.adobe.* | adobe | com.microsoft.word | com.microsoft.excel | com.microsoft.powerpoint | com.microsoft.outlook)
            return 0 ;;
        # Dev tools (owned by developer section)
        homebrew | pip | pypoetry | pdm | pnpm | yarn | go-build | gopls | deno | cocoapods | \
        org.swift.swiftpm | com.apple.dt.xcode* | ms-playwright* | uv | ruff | mypy | typescript | mbx | kitty)
            return 0 ;;
        # Password managers, VPNs, sync clients, AI models (never sweep blindly)
        *1password* | *agilebits* | *bitwarden* | *lastpass* | *dashlane* | *keepass* | *enpass* | \
        *tailscale* | *wireguard* | *nordvpn* | *expressvpn* | *protonvpn* | *mullvad* | *openvpn* | \
        *dropbox* | *onedrive* | *googledrive* | *box.desktop* | *backblaze* | \
        llama.cpp | *ollama* | *huggingface* | buzz)
            return 0 ;;
    esac
    return 1
}

_user_reverse_dns_owner_running() {
    local name="$1"
    # Match full bundle id if reverse-DNS, plus trailing product label when specific (>= 5 chars).
    if [[ "$name" == *.* ]]; then
        process_is_running "$name" && return 0
        local leaf="${name##*.}"
        if [[ ${#leaf} -ge 5 ]]; then
            case "$(to_lower "$leaf")" in
                client | helper | desktop | macos | agent | browser | cache | update | updater) ;;
                *) process_is_running "$leaf" && return 0 ;;
            esac
        fi
    fi
    return 1
}

_user_clean_generic_caches() {
    local uname="$1" uid="$2" uhome="$3"
    [[ "${CFG_CLEAN_SYSTEM_CACHES:-0}" == "1" ]] || return 0

    local caches_dir="$uhome/Library/Caches"
    _user_dir_is_physical "$uhome" "$caches_dir" || return 0

    local age_days="${CFG_CLEAN_SYSTEM_CACHE_AGE_DAYS:-14}"
    local entry base base_lower
    while IFS= read -r -d '' entry; do
        is_budget_exceeded && break
        [[ -e "$entry" && ! -L "$entry" ]] || continue
        base="${entry##*/}"
        base_lower=$(to_lower "$base")
        if _user_cache_name_is_excluded_from_generic_sweep "$base_lower"; then
            continue
        fi
        if is_protected_path "$entry"; then
            continue
        fi
        if _user_reverse_dns_owner_running "$base"; then
            continue
        fi
        if [[ -f "$entry" ]]; then
            _sys_is_older_than_days "$entry" "$age_days" || continue
            safe_remove_user_path "$entry" "$uhome" "$uid" "users" "User cache (${uname})" || true
        elif [[ -d "$entry" ]]; then
            if ! _sys_dir_has_recent_file "$entry" "$age_days"; then
                local has_f=""
                has_f=$(find -P "$entry" -maxdepth 5 -type f -print 2>/dev/null | head -n 1 || true)
                if [[ -n "$has_f" ]] || _sys_is_older_than_days "$entry" "$age_days"; then
                    safe_remove_user_path "$entry" "$uhome" "$uid" "users" "User cache (${uname})" || true
                fi
            else
                safe_find_delete_user "$entry" "$uhome" "$uid" "$age_days" "users" "User cache (${uname})" || true
            fi
        fi
    done < <(find -P "$caches_dir" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
}

_user_clean_saved_state_and_downloads() {
    local uname="$1" uid="$2" uhome="$3"
    local age_days="${CFG_MIN_AGE_DAYS:-7}"

    if [[ "${CFG_CLEAN_SAVED_STATE:-0}" == "1" ]]; then
        local ss_dir="$uhome/Library/Saved Application State"
        if _user_dir_is_physical "$uhome" "$ss_dir"; then
            local entry base app_id
            while IFS= read -r -d '' entry; do
                is_budget_exceeded && break
                [[ -e "$entry" && ! -L "$entry" ]] || continue
                base="${entry##*/}"
                case "$base" in
                    com.apple.*) continue ;;
                esac
                app_id="${base%.savedState}"
                if _user_reverse_dns_owner_running "$app_id"; then
                    continue
                fi
                if [[ -d "$entry" ]]; then
                    if ! _sys_dir_has_recent_file "$entry" "$age_days"; then
                        local has_f=""
                        has_f=$(find -P "$entry" -maxdepth 3 -type f -print 2>/dev/null | head -n 1 || true)
                        if [[ -n "$has_f" ]] || _sys_is_older_than_days "$entry" "$age_days"; then
                            safe_remove_user_path "$entry" "$uhome" "$uid" "users" "Saved Application State (${uname})" || true
                        fi
                    fi
                elif [[ -f "$entry" ]] && _sys_is_older_than_days "$entry" "$age_days"; then
                    safe_remove_user_path "$entry" "$uhome" "$uid" "users" "Saved Application State (${uname})" || true
                fi
            done < <(find -P "$ss_dir" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
        fi
    fi

    if [[ "${CFG_CLEAN_INCOMPLETE_DOWNLOADS:-0}" == "1" ]]; then
        local dl_dir="$uhome/Downloads"
        if _user_dir_is_physical "$uhome" "$dl_dir"; then
            local dl_item
            while IFS= read -r -d '' dl_item; do
                is_budget_exceeded && break
                [[ -e "$dl_item" && ! -L "$dl_item" ]] || continue
                if [[ -d "$dl_item" ]]; then
                    if ! _sys_dir_has_recent_file "$dl_item" "$age_days"; then
                        local has_f=""
                        has_f=$(find -P "$dl_item" -maxdepth 3 -type f -print 2>/dev/null | head -n 1 || true)
                        if [[ -n "$has_f" ]] || _sys_is_older_than_days "$dl_item" "$age_days"; then
                            safe_remove_user_path "$dl_item" "$uhome" "$uid" "users" "Incomplete download (${uname})" || true
                        fi
                    fi
                elif _sys_is_older_than_days "$dl_item" "$age_days"; then
                    safe_remove_user_path "$dl_item" "$uhome" "$uid" "users" "Incomplete download (${uname})" || true
                fi
            done < <(find -P "$dl_dir" -mindepth 1 -maxdepth 1 \( -name "*.download" -o -name "*.crdownload" -o -name "*.part" \) -print0 2>/dev/null)
        fi
    fi
}

# Clean Chromium profile caches (never ScriptCache, Cookies, Local Storage, History, Login Data).
_user_clean_chromium_app_support() {
    local uhome="$1" uid="$2" base_rel="$3" label="$4" cat="$5"
    local root_dir="$uhome/$base_rel"
    _user_dir_is_physical "$uhome" "$root_dir" || return 0

    local sub
    for sub in "ShaderCache" "GrShaderCache" "GraphiteDawnCache" "component_crx_cache" "extensions_crx_cache" "Crashpad/completed"; do
        _user_clean_dir_children "$uhome" "$uid" "$root_dir/$sub" "$cat" "$label" 0
    done

    local profile
    for profile in "$root_dir"/*; do
        is_budget_exceeded && break
        [[ -d "$profile" && ! -L "$profile" ]] || continue
        for sub in "Application Cache" "Cache" "Code Cache" "GPUCache" "DawnCache" "DawnGraphiteCache" "DawnWebGPUCache" "GrShaderCache" "GraphiteDawnCache" "Service Worker/CacheStorage"; do
            _user_clean_dir_children "$uhome" "$uid" "$profile/$sub" "$cat" "$label" 0
        done
    done
}

_user_clean_browsers() {
    local uname="$1" uid="$2" uhome="$3"
    [[ "${CFG_CLEAN_BROWSER_CACHES:-0}" == "1" ]] || return 0

    # Safari & WebKit (TCC/FDA-protected on modern macOS)
    if [[ "${HOST_FDA_STATUS:-DENIED}" != "GRANTED" ]]; then
        if [[ -d "$uhome/Library/Caches/com.apple.Safari" ]]; then
            record_task_outcome SKIPPED "TCC" "Skipped Safari caches for ${uname} (no FDA)"
        fi
    elif process_is_running "Safari"; then
        log_info "BROWSERS" "Skipping Safari caches for ${uname} (Safari running)"
    else
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/com.apple.Safari" "browsers" "Safari cache" 0
        local wk_dir
        for wk_dir in "$uhome/Library/Caches"/com.apple.WebKit.*; do
            [[ -d "$wk_dir" && ! -L "$wk_dir" ]] || continue
            _user_clean_dir_children "$uhome" "$uid" "$wk_dir" "browsers" "WebKit cache" 0
        done
    fi

    # Google Chrome
    if process_is_running "Google Chrome"; then
        log_info "BROWSERS" "Skipping Chrome caches for ${uname} (Google Chrome running)"
    else
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/Google/Chrome" "browsers" "Chrome cache" 0
        _user_clean_chromium_app_support "$uhome" "$uid" "Library/Application Support/Google/Chrome" "Chrome profile cache" "browsers"
    fi

    # Microsoft Edge
    if process_is_running "Microsoft Edge"; then
        log_info "BROWSERS" "Skipping Edge caches for ${uname} (Microsoft Edge running)"
    else
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/com.microsoft.edgemac" "browsers" "Edge cache" 0
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/Microsoft Edge" "browsers" "Edge cache" 0
        _user_clean_chromium_app_support "$uhome" "$uid" "Library/Application Support/Microsoft Edge" "Edge profile cache" "browsers"
    fi

    # Brave Browser
    if process_is_running "Brave Browser"; then
        log_info "BROWSERS" "Skipping Brave caches for ${uname} (Brave Browser running)"
    else
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/BraveSoftware/Brave-Browser" "browsers" "Brave cache" 0
        _user_clean_chromium_app_support "$uhome" "$uid" "Library/Application Support/BraveSoftware/Brave-Browser" "Brave profile cache" "browsers"
    fi

    # Firefox (only cache2/startupCache/shader-cache, never places/cookies/logins)
    if process_is_running "firefox" || process_is_running "Firefox"; then
        log_info "BROWSERS" "Skipping Firefox caches for ${uname} (Firefox running)"
    else
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/Firefox" "browsers" "Firefox cache" 0
        local ff_profiles="$uhome/Library/Application Support/Firefox/Profiles"
        if _user_dir_is_physical "$uhome" "$ff_profiles"; then
            local ff_prof sub
            for ff_prof in "$ff_profiles"/*; do
                [[ -d "$ff_prof" && ! -L "$ff_prof" ]] || continue
                for sub in "cache2" "startupCache" "shader-cache"; do
                    _user_clean_dir_children "$uhome" "$uid" "$ff_prof/$sub" "browsers" "Firefox profile cache" 0
                done
            done
        fi
    fi

    # Arc
    if process_is_running "Arc"; then
        log_info "BROWSERS" "Skipping Arc caches for ${uname} (Arc running)"
    else
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/company.thebrowser.Browser" "browsers" "Arc cache" 0
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/Arc" "browsers" "Arc cache" 0
        _user_clean_chromium_app_support "$uhome" "$uid" "Library/Application Support/Arc/User Data" "Arc profile cache" "browsers"
    fi

    # Vivaldi
    if process_is_running "Vivaldi"; then
        log_info "BROWSERS" "Skipping Vivaldi caches for ${uname} (Vivaldi running)"
    else
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/com.vivaldi.Vivaldi" "browsers" "Vivaldi cache" 0
        _user_clean_chromium_app_support "$uhome" "$uid" "Library/Application Support/Vivaldi" "Vivaldi profile cache" "browsers"
    fi
}

_user_clean_app_caches() {
    local uname="$1" uid="$2" uhome="$3"
    [[ "${CFG_CLEAN_APP_CACHES:-0}" == "1" ]] || return 0

    # Slack
    if ! process_is_running "Slack"; then
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/com.tinyspeck.slackmacgap" "apps" "Slack cache" 0
        local slack_as="$uhome/Library/Application Support/Slack"
        local sub
        for sub in "Cache" "Code Cache" "GPUCache" "DawnCache" "DawnGraphiteCache" "DawnWebGPUCache" "logs" "Service Worker/CacheStorage"; do
            _user_clean_dir_children "$uhome" "$uid" "$slack_as/$sub" "apps" "Slack app cache" 0
        done
    else
        log_info "APPS" "Skipping Slack caches for ${uname} (Slack running)"
    fi

    # Microsoft Teams (new & classic)
    if ! process_is_running "MSTeams" && ! process_is_running "Microsoft Teams"; then
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/com.microsoft.teams2" "apps" "Microsoft Teams cache" 0
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/com.microsoft.teams" "apps" "Microsoft Teams cache" 0
        local teams_as="$uhome/Library/Application Support/Microsoft/Teams"
        local sub
        for sub in "Cache" "Application Cache" "Code Cache" "GPUCache" "logs" "tmp"; do
            _user_clean_dir_children "$uhome" "$uid" "$teams_as/$sub" "apps" "Microsoft Teams legacy cache" 0
        done
    fi

    # Zoom
    if ! process_is_running "zoom.us"; then
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/us.zoom.xos" "apps" "Zoom cache" 0
    fi

    # Microsoft Office
    process_is_running "Microsoft Word" || _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/com.microsoft.Word" "apps" "Word cache" 0
    process_is_running "Microsoft Excel" || _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/com.microsoft.Excel" "apps" "Excel cache" 0
    process_is_running "Microsoft PowerPoint" || _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/com.microsoft.Powerpoint" "apps" "PowerPoint cache" 0
    process_is_running "Microsoft Outlook" || _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/com.microsoft.Outlook" "apps" "Outlook cache" 0
    process_is_running "Microsoft OneNote" || _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/com.microsoft.onenote.mac" "apps" "OneNote cache" 0

    # Adobe & Adobe Media Cache
    if ! process_is_running "Adobe Premiere" && ! process_is_running "After Effects" && \
        ! process_is_running "Photoshop" && ! process_is_running "Illustrator" && \
        ! process_is_running "Media Encoder" && ! process_is_running "Lightroom"; then
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/Adobe" "apps" "Adobe cache" 0
        local adobe_c
        for adobe_c in "$uhome/Library/Caches"/com.adobe.*; do
            [[ -d "$adobe_c" && ! -L "$adobe_c" ]] || continue
            [[ "${adobe_c##*/}" == com.adobe.gcclient* ]] && continue
            _user_clean_dir_children "$uhome" "$uid" "$adobe_c" "apps" "Adobe app cache" 0
        done
        local sub
        for sub in "Media Cache Files" "Media Cache" "Peak Files"; do
            _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Application Support/Adobe/Common/$sub" "apps" "Adobe media cache" 0
        done
    fi

    # Figma
    if ! process_is_running "Figma"; then
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/com.figma.Desktop" "apps" "Figma cache" 0
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/com.figma.agent" "apps" "Figma agent cache" 0
        local figma_prof leaf
        for figma_prof in "$uhome/Library/Application Support/Figma/DesktopProfile"/*; do
            [[ -d "$figma_prof" && ! -L "$figma_prof" ]] || continue
            for leaf in "Cache" "Code Cache" "GPUCache" "DawnGraphiteCache" "DawnWebGPUCache"; do
                _user_clean_dir_children "$uhome" "$uid" "$figma_prof/$leaf" "apps" "Figma profile cache" 0
            done
        done
    fi

    # Notion
    if ! process_is_running "Notion"; then
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/notion.id" "apps" "Notion cache" 0
        local notion_part leaf
        for notion_part in "$uhome/Library/Application Support/Notion/Partitions"/*; do
            [[ -d "$notion_part" && ! -L "$notion_part" ]] || continue
            for leaf in "Cache" "Code Cache" "Service Worker/CacheStorage"; do
                _user_clean_dir_children "$uhome" "$uid" "$notion_part/$leaf" "apps" "Notion partition cache" 0
            done
        done
    fi

    # Discord
    if ! process_is_running "Discord"; then
        local disc_c
        for disc_c in "$uhome/Library/Caches"/com.hnc.Discord*; do
            [[ -d "$disc_c" && ! -L "$disc_c" ]] || continue
            _user_clean_dir_children "$uhome" "$uid" "$disc_c" "apps" "Discord cache" 0
        done
        local leaf
        for leaf in "Cache" "Code Cache" "GPUCache" "DawnCache" "DawnGraphiteCache" "DawnWebGPUCache"; do
            _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Application Support/discord/$leaf" "apps" "Discord app cache" 0
        done
    fi

    # Spotify (NEVER remove Data/Storage/*ffline* — preserves offline downloaded music!)
    if ! process_is_running "Spotify"; then
        local spot_root="$uhome/Library/Caches/com.spotify.client"
        if _user_dir_is_physical "$uhome" "$spot_root"; then
            local s_entry s_base s_lower
            while IFS= read -r -d '' s_entry; do
                [[ -e "$s_entry" && ! -L "$s_entry" ]] || continue
                s_base="${s_entry##*/}"
                s_lower=$(to_lower "$s_base")
                case "$s_lower" in
                    data | storage | *offline*) continue ;;
                esac
                safe_remove_user_path "$s_entry" "$uhome" "$uid" "apps" "Spotify cache" || true
            done < <(find -P "$spot_root" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
        fi
    fi

    # VS Code
    if ! process_is_running "Visual Studio Code" && ! process_is_running "Code Helper" && ! process_is_running "com.microsoft.VSCode"; then
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/com.microsoft.VSCode" "apps" "VS Code cache" 0
        local leaf
        for leaf in "Cache" "CachedData" "CachedExtensionVSIXs" "Code Cache" "GPUCache" "DawnGraphiteCache" "DawnWebGPUCache" "logs"; do
            _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Application Support/Code/$leaf" "apps" "VS Code app cache" 0
        done
        local ws
        for ws in "$uhome/Library/Application Support/Code/WebStorage"/*; do
            [[ -d "$ws" && ! -L "$ws" ]] || continue
            _user_clean_dir_children "$uhome" "$uid" "$ws/CacheStorage" "apps" "VS Code web cache" 0
        done
    fi

    # Cursor
    if ! process_is_running "Cursor"; then
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/com.todesktop.230313mzl4w4u92" "apps" "Cursor cache" 0
        local leaf
        for leaf in "Cache" "CachedData" "CachedExtensionVSIXs" "Code Cache" "GPUCache" "DawnGraphiteCache" "DawnWebGPUCache" "logs"; do
            _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Application Support/Cursor/$leaf" "apps" "Cursor app cache" 0
        done
    fi

    # Claude Desktop & Obsidian
    if ! process_is_running "Claude"; then
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/com.anthropic.claudefordesktop" "apps" "Claude Desktop cache" 0
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Logs/Claude" "apps" "Claude Desktop logs" 0
        local leaf
        for leaf in "Cache" "Code Cache" "GPUCache" "DawnGraphiteCache" "DawnWebGPUCache" "sentry"; do
            _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Application Support/Claude/$leaf" "apps" "Claude Desktop app cache" 0
        done
    fi
    if ! process_is_running "Obsidian"; then
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/md.obsidian" "apps" "Obsidian cache" 0
    fi
}

_user_clean_containers() {
    local uname="$1" uid="$2" uhome="$3"
    [[ "${CFG_CLEAN_CONTAINERS:-0}" == "1" ]] || return 0

    if [[ "${HOST_FDA_STATUS:-DENIED}" != "GRANTED" ]]; then
        record_task_outcome SKIPPED "TCC" "Skipped sandboxed containers for ${uname} (no FDA)"
        return 0
    fi

    # ~/Library/Containers/<bundle_id>/Data/Library/Caches
    local containers_dir="$uhome/Library/Containers"
    if _user_dir_is_physical "$uhome" "$containers_dir"; then
        local cdir bundle_id
        while IFS= read -r -d '' cdir; do
            is_budget_exceeded && break
            [[ -d "$cdir" && ! -L "$cdir" ]] || continue
            bundle_id="${cdir##*/}"
            [[ "$bundle_id" != .* ]] || continue
            if is_protected_path "$cdir"; then
                continue
            fi
            if _user_reverse_dns_owner_running "$bundle_id"; then
                continue
            fi
            _user_clean_dir_children "$uhome" "$uid" "$cdir/Data/Library/Caches" "apps" "Sandboxed container cache (${bundle_id})" 0
        done < <(find -P "$containers_dir" -mindepth 1 -maxdepth 1 -type d -print0 2>/dev/null)
    fi

    # ~/Library/Group Containers/<group_id> (skip Apple system group containers except contentdelivery logs & Handoff)
    local gc_dir="$uhome/Library/Group Containers"
    if _user_dir_is_physical "$uhome" "$gc_dir"; then
        local gdir gid sub
        while IFS= read -r -d '' gdir; do
            is_budget_exceeded && break
            [[ -d "$gdir" && ! -L "$gdir" ]] || continue
            gid="${gdir##*/}"
            [[ "$gid" != .* ]] || continue
            case "$gid" in
                group.com.apple.contentdelivery)
                    _user_clean_dir_children "$uhome" "$uid" "$gdir/Logs" "apps" "Group container logs" 0
                    _user_clean_dir_children "$uhome" "$uid" "$gdir/Library/Logs" "apps" "Group container logs" 0
                    continue
                    ;;
                com.apple.* | group.com.apple.* | systemgroup.com.apple.*)
                    continue
                    ;;
            esac
            if is_protected_path "$gdir"; then
                continue
            fi
            for sub in "Logs" "Library/Logs" "tmp" "Library/tmp" "Caches" "Library/Caches"; do
                _user_clean_dir_children "$uhome" "$uid" "$gdir/$sub" "apps" "Group container cache (${gid})" 0
            done
        done < <(find -P "$gc_dir" -mindepth 1 -maxdepth 1 -type d -print0 2>/dev/null)
    fi

    # Handoff / Universal Clipboard shared-pasteboard (> 60m old to protect active transfers)
    local handoff_dir="$uhome/Library/Group Containers/group.com.apple.coreservices.useractivityd/shared-pasteboard"
    if _user_dir_is_physical "$uhome" "$handoff_dir"; then
        local h_item
        while IFS= read -r -d '' h_item; do
            is_budget_exceeded && break
            [[ -e "$h_item" && ! -L "$h_item" ]] || continue
            if _sys_is_older_than_minutes "$h_item" 60; then
                safe_remove_user_path "$h_item" "$uhome" "$uid" "apps" "Handoff shared-pasteboard" || true
            fi
        done < <(find -P "$handoff_dir" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
    fi
}

_user_clean_mail_downloads() {
    local uname="$1" uid="$2" uhome="$3"
    [[ "${CFG_CLEAN_MAIL_DOWNLOADS:-0}" == "1" ]] || return 0

    if [[ "${HOST_FDA_STATUS:-DENIED}" != "GRANTED" ]]; then
        record_task_outcome SKIPPED "MAIL" "Skipped Mail Downloads for ${uname} (no FDA)"
        return 0
    fi
    if process_is_running "Mail"; then
        record_task_outcome SKIPPED "MAIL" "Skipped Mail Downloads for ${uname} (Mail running)"
        return 0
    fi

    local mail_dir
    for mail_dir in \
        "$uhome/Library/Mail Downloads" \
        "$uhome/Library/Containers/com.apple.mail/Data/Library/Mail Downloads"; do
        _user_dir_is_physical "$uhome" "$mail_dir" || continue
        _user_clean_dir_children "$uhome" "$uid" "$mail_dir" "apps" "Mail Downloads (${uname})" 30
    done
}

_user_clean_trash() {
    local uname="$1" uid="$2" uhome="$3"
    local trash_days="${CFG_CLEAN_TRASH_DAYS:-0}"
    [[ "$trash_days" =~ ^[0-9]+$ && "$trash_days" -gt 0 ]] || return 0

    if [[ "${HOST_FDA_STATUS:-DENIED}" != "GRANTED" ]]; then
        record_task_outcome SKIPPED "TRASH" "Skipped Trash for ${uname} (no FDA)"
        return 0
    fi

    local trash_dir="$uhome/.Trash"
    _user_dir_is_physical "$uhome" "$trash_dir" || return 0
    _user_clean_dir_children "$uhome" "$uid" "$trash_dir" "trash" "User Trash (${uname})" "$trash_days"
}

run_users_and_apps_cleanup() {
    enumerate_target_users

    if [[ ${#TARGET_USER_LIST[@]} -eq 0 ]]; then
        record_task_outcome SKIPPED "USERS" "No target users matched targetUsers=${CFG_TARGET_USERS:-ALL}"
        return 0
    fi

    local before_items="${STAT_ITEMS_REMOVED:-0}"
    local before_kb=$((
        ${RECLAIMED_USERS_KB:-0} +
        ${RECLAIMED_BROWSERS_KB:-0} +
        ${RECLAIMED_APPS_KB:-0} +
        ${RECLAIMED_TRASH_KB:-0}
    ))

    local user_entry uname uid uhome
    for user_entry in "${TARGET_USER_LIST[@]}"; do
        if is_budget_exceeded; then
            record_warning "USERS" "Runtime budget exceeded; skipping remaining user homes"
            break
        fi
        IFS=':' read -r uname uid uhome <<< "$user_entry"
        log_info "USERS" "Processing user '${uname}' (uid=${uid}, home=$(rmm_strip_test_root "$uhome"))"

        _user_clean_safe_baseline "$uname" "$uid" "$uhome"
        is_budget_exceeded || _user_clean_generic_caches "$uname" "$uid" "$uhome"
        is_budget_exceeded || _user_clean_saved_state_and_downloads "$uname" "$uid" "$uhome"
        is_budget_exceeded || _user_clean_browsers "$uname" "$uid" "$uhome"
        is_budget_exceeded || _user_clean_app_caches "$uname" "$uid" "$uhome"
        is_budget_exceeded || _user_clean_containers "$uname" "$uid" "$uhome"
        is_budget_exceeded || _user_clean_mail_downloads "$uname" "$uid" "$uhome"
        is_budget_exceeded || _user_clean_trash "$uname" "$uid" "$uhome"

        if [[ "${CFG_CLEAN_DEV_CACHES:-0}" == "1" || "${CFG_CLEAN_DEV_SAFE_SUBSET:-0}" == "1" ]]; then
            is_budget_exceeded || run_developer_cleanup_for_user "$uname" "$uid" "$uhome"
        fi
    done

    local after_kb=$((
        ${RECLAIMED_USERS_KB:-0} +
        ${RECLAIMED_BROWSERS_KB:-0} +
        ${RECLAIMED_APPS_KB:-0} +
        ${RECLAIMED_TRASH_KB:-0}
    ))
    local delta_items=$(( ${STAT_ITEMS_REMOVED:-0} - before_items ))
    local delta_kb=$(( after_kb - before_kb ))
    if [[ $delta_items -gt 0 || $delta_kb -gt 0 ]]; then
        record_task_outcome APPLIED "USERS" "Processed ${#TARGET_USER_LIST[@]} user(s) (${delta_items} item(s), $(bytes_to_human_kb "$delta_kb"))"
    else
        record_task_outcome UNCHANGED "USERS" "Processed ${#TARGET_USER_LIST[@]} user(s); no eligible items found"
    fi
}

# === MODULE: 60_clean_developer.sh ===
# 60_clean_developer.sh — Homebrew, Xcode/Simulator, language package managers,
# Docker, and AI/MCP developer cache cleanup.
# Adapted from tw93/Mole (commit bc64b137) and PureMac/poo for headless Datto RMM.
#
# Copyright (C) 2026 Datto RMM macOS Maintenance contributors
# SPDX-License-Identifier: GPL-3.0-or-later

_dev_parse_brew_freed_kb() {
    local text="${1:-}"
    local size_str=""
    size_str=$(printf '%s\n' "$text" | sed -nE 's/^==> This operation (has freed|would free) approximately ([0-9]+(\.[0-9]+)?[A-Za-z]+) of disk space\.$/\2/p' | tail -n 1 || true)
    [[ -n "$size_str" ]] || {
        printf '0\n'
        return 0
    }
    local re='^([0-9]+)(\.([0-9]))?(B|KB|MB|GB)$'
    if [[ "$size_str" =~ $re ]]; then
        local whole="${BASH_REMATCH[1]}"
        local frac="${BASH_REMATCH[3]:-0}"
        local unit="${BASH_REMATCH[4]}"
        local tenths=$((10#$whole * 10 + 10#$frac))
        local mult=1
        case "$unit" in
            KB) mult=1000 ;;
            MB) mult=1000000 ;;
            GB) mult=1000000000 ;;
        esac
        printf '%s\n' $(((tenths * mult + 10239) / 10240))
    else
        printf '0\n'
    fi
}

_dev_parse_docker_reclaimed_kb() {
    local text="${1:-}"
    printf '%s\n' "$text" | awk '
        /^Total( reclaimed space)?:[ \t]/ {
            v = $NF
            if (match(v, /^[0-9.]+/) == 0) next
            n = substr(v, 1, RLENGTH) + 0
            u = substr(v, RLENGTH + 1)
            m = 0
            if (u == "B") m = 1
            else if (u == "kB" || u == "KB") m = 1000
            else if (u == "MB") m = 1000000
            else if (u == "GB") m = 1000000000
            else if (u == "TB") m = 1000000000000
            if (m > 0) total += n * m
        }
        END { printf "%.0f\n", (total + 1023) / 1024 }
    ' 2>/dev/null || printf '0\n'
}

_dev_brew_service_log_name_ok() {
    local name="$1"
    case "$name" in
        *.log | *.log.gz) return 0 ;;
    esac
    [[ "$name" =~ \.log\.[0-9]+(\.gz)?$ ]]
}

_dev_clean_single_brew_prefix() {
    local brew_bin="$1"
    local brew_prefix="${brew_bin%/bin/brew}"
    [[ -x "$brew_bin" && -d "$brew_prefix" ]] || return 0

    local brew_uid=""
    brew_uid=$(get_file_uid "$brew_prefix" 2>/dev/null || echo "")
    if [[ ! "$brew_uid" =~ ^[0-9]+$ ]]; then
        brew_uid=$(get_file_uid "$brew_bin" 2>/dev/null || echo "")
    fi
    if [[ ! "$brew_uid" =~ ^[0-9]+$ ]]; then
        record_warning "DEV" "Unable to determine owner UID for Homebrew prefix $(rmm_strip_test_root "$brew_prefix")"
        return 0
    fi
    if [[ "${RMM_TEST_MODE:-0}" != "1" && "$brew_uid" -eq 0 ]]; then
        log_warn "DEV" "Homebrew prefix $(rmm_strip_test_root "$brew_prefix") is root-owned; skipping brew cleanup for safety"
        return 0
    fi

    local brew_uname=""
    brew_uname=$(id -nu "$brew_uid" 2>/dev/null || echo "user")

    # Snapshot active bin/sbin symlinks pointing into Cellar before brew cleanup.
    local -a snap_paths=()
    local -a snap_targets=()
    local -a snap_resolved=()
    local cellar_dir="$brew_prefix/Cellar"
    if [[ -d "$cellar_dir" && ! -L "$cellar_dir" ]]; then
        local cellar_phys link_dir lpath ltarget res_target
        cellar_phys=$(cd -P "$cellar_dir" 2>/dev/null && pwd -P || printf '%s' "$cellar_dir")
        for link_dir in "$brew_prefix/bin" "$brew_prefix/sbin"; do
            [[ -d "$link_dir" && ! -L "$link_dir" ]] || continue
            while IFS= read -r -d '' lpath; do
                ltarget=$(readlink "$lpath" 2>/dev/null || true)
                case "$ltarget" in
                    "$cellar_phys"/* | "$cellar_dir"/*)
                        res_target="$ltarget"
                        ;;
                    ../Cellar/*)
                        res_target="$cellar_phys/${ltarget#../Cellar/}"
                        ;;
                    *) continue ;;
                esac
                [[ "$res_target" != *".."* && -e "$res_target" ]] || continue
                snap_paths[${#snap_paths[@]}]="$lpath"
                snap_targets[${#snap_targets[@]}]="$ltarget"
                snap_resolved[${#snap_resolved[@]}]="$res_target"
            done < <(find -P "$link_dir" -mindepth 1 -maxdepth 1 -type l -print0 2>/dev/null)
        done
    fi

    export HOMEBREW_NO_ENV_HINTS=1 HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_AUTOREMOVE=1 HOMEBREW_NO_COLOR=1 NONINTERACTIVE=1

    local brew_out="" brew_rc=0
    if [[ "${CFG_DRY_RUN:-0}" == "1" ]]; then
        brew_out=$(run_as_user "$brew_uname" "$brew_uid" 120 "$brew_bin" cleanup --prune=30 -n 2>&1) || brew_rc=$?
        if [[ $brew_rc -eq 0 ]]; then
            local dry_kb
            dry_kb=$(_dev_parse_brew_freed_kb "$brew_out")
            [[ "$dry_kb" =~ ^[0-9]+$ ]] || dry_kb=0
            [[ $dry_kb -gt 0 ]] && record_reclaimed_kb "dev" "$dry_kb" 0
            log_info "DEV" "[DRY-RUN] Homebrew preview at $(rmm_strip_test_root "$brew_prefix") (~$(bytes_to_human_kb "$dry_kb"))"
            record_task_outcome APPLIED "DEV" "[DRY-RUN] Homebrew cleanup preview (~$(bytes_to_human_kb "$dry_kb"))"
        else
            log_info "DEV" "[DRY-RUN] Homebrew preview returned exit=${brew_rc}"
            record_task_outcome UNCHANGED "DEV" "[DRY-RUN] Homebrew cleanup preview exited ${brew_rc}"
        fi
    else
        brew_out=$(run_as_user "$brew_uname" "$brew_uid" 120 "$brew_bin" cleanup --prune=30 2>&1) || brew_rc=$?

        # Restore any active symlinks inadvertently unlinked by brew cleanup.
        if [[ ${#snap_paths[@]} -gt 0 ]]; then
            local idx restored=0
            for ((idx = 0; idx < ${#snap_paths[@]}; idx++)); do
                local sp="${snap_paths[$idx]}"
                local st="${snap_targets[$idx]}"
                local sr="${snap_resolved[$idx]}"
                if [[ ! -e "$sp" && ! -L "$sp" && -e "$sr" ]]; then
                    if run_as_user "$brew_uname" "$brew_uid" 10 ln -s "$st" "$sp" >/dev/null 2>&1; then
                        restored=$((restored + 1))
                    fi
                fi
            done
            if [[ $restored -gt 0 ]]; then
                log_info "DEV" "Restored ${restored} active Homebrew symlink(s) under $(rmm_strip_test_root "$brew_prefix")"
            fi
        fi

        if [[ $brew_rc -eq 0 ]]; then
            local freed_kb rem_cnt
            freed_kb=$(_dev_parse_brew_freed_kb "$brew_out")
            [[ "$freed_kb" =~ ^[0-9]+$ ]] || freed_kb=0
            rem_cnt=$(printf '%s\n' "$brew_out" | grep -c "Removing:" 2>/dev/null || echo 0)
            [[ "$rem_cnt" =~ ^[0-9]+$ ]] || rem_cnt=0
            if [[ $freed_kb -gt 0 || $rem_cnt -gt 0 ]]; then
                record_reclaimed_kb "dev" "$freed_kb" "$rem_cnt"
                record_task_outcome APPLIED "DEV" "Homebrew cleanup (${rem_cnt} item(s), $(bytes_to_human_kb "$freed_kb"))"
            else
                record_task_outcome UNCHANGED "DEV" "Homebrew already clean at $(rmm_strip_test_root "$brew_prefix")"
            fi
        elif [[ $brew_rc -eq 124 ]]; then
            record_warning "DEV" "Homebrew cleanup timed out at $(rmm_strip_test_root "$brew_prefix")"
            record_task_outcome FAILED "DEV" "Homebrew cleanup timed out"
        else
            record_warning "DEV" "Homebrew cleanup failed (exit=${brew_rc}) at $(rmm_strip_test_root "$brew_prefix")"
            record_task_outcome FAILED "DEV" "Homebrew cleanup failed (exit=${brew_rc})"
        fi
    fi

    # Clean aged Homebrew service logs (<prefix>/var/log), preserving open logs.
    local brew_var_log="$brew_prefix/var/log"
    if [[ -d "$brew_var_log" && ! -L "$brew_var_log" && ! -L "$brew_prefix/var" ]] && ! is_budget_exceeded; then
        local age_days="${CFG_MIN_AGE_DAYS:-7}"
        local log_file
        while IFS= read -r -d '' log_file; do
            is_budget_exceeded && break
            [[ -f "$log_file" && ! -L "$log_file" ]] || continue
            _dev_brew_service_log_name_ok "${log_file##*/}" || continue
            _sys_is_older_than_days "$log_file" "$age_days" || continue
            safe_remove_user_path "$log_file" "$brew_var_log" "$brew_uid" "dev" "Homebrew service log" || true
        done < <(find -P "$brew_var_log" -mindepth 1 -maxdepth 2 -type f -print0 2>/dev/null)
    fi
}

run_developer_cleanup_system() {
    if [[ "${CFG_CLEAN_DEV_CACHES:-0}" != "1" && "${CFG_CLEAN_DEV_SAFE_SUBSET:-0}" != "1" ]]; then
        record_task_outcome SKIPPED "DEV" "System developer cleanup disabled by profile/configuration"
        return 0
    fi

    if is_budget_exceeded; then
        record_warning "DEV" "Runtime budget exceeded before system developer cleanup"
        return 0
    fi

    local -a brew_candidates=()
    if [[ "${HOST_ARCH_HW:-}" == "arm64" ]]; then
        brew_candidates=("$(rmm_path "/opt/homebrew/bin/brew")" "$(rmm_path "/usr/local/bin/brew")")
    else
        brew_candidates=("$(rmm_path "/usr/local/bin/brew")" "$(rmm_path "/opt/homebrew/bin/brew")")
    fi

    local -a seen_prefixes=()
    local found_brew=0
    local cand prefix phys_prefix known
    for cand in "${brew_candidates[@]}"; do
        is_budget_exceeded && break
        [[ -x "$cand" ]] || continue
        prefix="${cand%/bin/brew}"
        [[ -d "$prefix" ]] || continue
        phys_prefix=$(cd -P "$prefix" 2>/dev/null && pwd -P || printf '%s' "$prefix")
        known=0
        if [[ ${#seen_prefixes[@]} -gt 0 ]]; then
            local sp
            for sp in "${seen_prefixes[@]}"; do
                [[ "$sp" == "$phys_prefix" ]] && known=1 && break
            done
        fi
        [[ $known -eq 0 ]] || continue
        seen_prefixes[${#seen_prefixes[@]}]="$phys_prefix"
        found_brew=1
        _dev_clean_single_brew_prefix "$cand"
    done

    if [[ $found_brew -eq 0 ]]; then
        record_task_outcome UNAVAILABLE "DEV" "Homebrew not installed"
    fi
}

_dev_user_safe_subset() {
    local uname="$1" uid="$2" uhome="$3"

    # Clang module caches (guarded against active compilers/Xcode)
    if ! process_is_running "clang" && ! process_is_running "swiftc" && \
        ! process_is_running "Xcode" && ! process_is_running "xcodebuild"; then
        local clang_dir
        for clang_dir in "$uhome/Library/Caches"/org.llvm.clang*; do
            [[ -d "$clang_dir" && ! -L "$clang_dir" ]] || continue
            _user_clean_dir_children "$uhome" "$uid" "$clang_dir" "dev" "Clang module cache (${uname})" 0
        done
    fi

    # Homebrew user download caches ONLY (preserve api/ and bootsnap/ and locks/)
    _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/Homebrew/downloads" "dev" "Homebrew user downloads (${uname})" 0
    _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/Homebrew/Cask" "dev" "Homebrew Cask downloads (${uname})" 0
}

_dev_user_xcode_and_simulators() {
    local uname="$1" uid="$2" uhome="$3"

    if process_is_running "Xcode" || process_is_running "xcodebuild" || process_is_running "xctest"; then
        record_task_outcome SKIPPED "DEV" "Skipped Xcode caches for ${uname} (Xcode/xcodebuild running)"
        return 0
    fi

    _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Developer/Xcode/DerivedData" "dev" "Xcode DerivedData (${uname})" 0
    _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Developer/Xcode/DerivedData/ModuleCache.noindex" "dev" "Xcode ModuleCache (${uname})" 0
    _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Developer/Xcode/DerivedData/CompilationCache.noindex" "dev" "Xcode CompilationCache (${uname})" 0
    _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Developer/Xcode/iOS Device Logs" "dev" "Xcode iOS Device Logs (${uname})" 0
    _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Developer/Xcode/watchOS Device Logs" "dev" "Xcode watchOS Device Logs (${uname})" 0
    _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Developer/Xcode/Products" "dev" "Xcode Products (${uname})" 0
    _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/com.apple.dt.Xcode" "dev" "Xcode cache (${uname})" 0
    _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/com.apple.dt.xcodebuild" "dev" "xcodebuild cache (${uname})" 0
    _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Developer/Xcode/UserData/IB Support" "dev" "Xcode IB Support (${uname})" 0

    if ! process_is_running "Simulator" && ! process_is_running "simctl" && ! process_is_running "launchd_sim"; then
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Developer/CoreSimulator/Caches" "dev" "CoreSimulator caches (${uname})" 0
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Logs/CoreSimulator" "dev" "CoreSimulator logs (${uname})" 0

        if command -v xcrun >/dev/null 2>&1; then
            local booted_out=""
            booted_out=$(run_as_user "$uname" "$uid" 10 xcrun simctl list devices booted -j 2>/dev/null || true)
            if [[ "$booted_out" == *'"udid"'* || "$booted_out" == *'"Booted"'* ]]; then
                log_info "DEV" "Booted simulator detected for ${uname}; skipping simctl delete unavailable"
            elif [[ "${CFG_DRY_RUN:-0}" == "1" ]]; then
                log_info "DEV" "[DRY-RUN] Would run xcrun simctl delete unavailable for ${uname}"
            else
                local sim_rc=0
                run_as_user "$uname" "$uid" 60 xcrun simctl delete unavailable >/dev/null 2>&1 || sim_rc=$?
                if [[ $sim_rc -eq 0 ]]; then
                    record_task_outcome APPLIED "DEV" "Cleaned unavailable Xcode simulators for ${uname}"
                else
                    log_debug "DEV" "xcrun simctl delete unavailable exited ${sim_rc} for ${uname}"
                fi
            fi
        fi
    else
        record_task_outcome SKIPPED "DEV" "Skipped Simulator cleanup for ${uname} (Simulator running)"
    fi
}

_dev_user_js_tools() {
    local uname="$1" uid="$2" uhome="$3"

    # npm (never delete _npx!)
    if ! process_is_running "npm"; then
        if [[ "${CFG_DRY_RUN:-0}" != "1" ]] && command -v npm >/dev/null 2>&1; then
            run_as_user "$uname" "$uid" 60 npm cache clean --force >/dev/null 2>&1 || true
        fi
        _user_clean_dir_children "$uhome" "$uid" "$uhome/.npm/_cacache" "dev" "npm cache (${uname})" 0
        _user_clean_dir_children "$uhome" "$uid" "$uhome/.npm/_logs" "dev" "npm logs (${uname})" 0
        _user_clean_dir_children "$uhome" "$uid" "$uhome/.npm/_prebuilds" "dev" "npm prebuilds (${uname})" 0
    fi

    # pnpm (never delete dlx!)
    if ! process_is_running "pnpm"; then
        if [[ "${CFG_DRY_RUN:-0}" != "1" ]] && command -v pnpm >/dev/null 2>&1; then
            COREPACK_ENABLE_NETWORK=0 COREPACK_ENABLE_DOWNLOAD_PROMPT=0 \
                run_as_user "$uname" "$uid" 60 pnpm store prune >/dev/null 2>&1 || true
        fi
        local pnpm_meta
        for pnpm_meta in "$uhome/Library/Caches/pnpm"/metadata*; do
            [[ -d "$pnpm_meta" && ! -L "$pnpm_meta" ]] || continue
            _user_clean_dir_children "$uhome" "$uid" "$pnpm_meta" "dev" "pnpm metadata cache (${uname})" 0
        done
    fi

    # yarn & bun (never delete ~/.bun/bin)
    _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/Yarn" "dev" "Yarn cache (${uname})" 0
    if ! process_is_running "bun" && ! process_is_running "bunx"; then
        _user_clean_dir_children "$uhome" "$uid" "$uhome/.bun/install/cache" "dev" "Bun cache (${uname})" 0
    fi
}

_dev_user_python_go_rust() {
    local uname="$1" uid="$2" uhome="$3"

    # pip / pip3
    if [[ "${CFG_DRY_RUN:-0}" != "1" ]]; then
        if command -v pip3 >/dev/null 2>&1; then
            run_as_user "$uname" "$uid" 60 pip3 cache purge >/dev/null 2>&1 || true
        elif command -v pip >/dev/null 2>&1; then
            run_as_user "$uname" "$uid" 60 pip cache purge >/dev/null 2>&1 || true
        fi
    fi
    _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/pip" "dev" "pip cache (${uname})" 0
    _user_clean_dir_children "$uhome" "$uid" "$uhome/.cache/pip" "dev" "pip cache (${uname})" 0

    # uv (use uv cache prune when installed; direct cache dir cleanup otherwise)
    if ! process_is_running "uv" && ! process_is_running "uvx"; then
        if command -v uv >/dev/null 2>&1; then
            if [[ "${CFG_DRY_RUN:-0}" != "1" ]]; then
                run_as_user "$uname" "$uid" 30 uv cache prune >/dev/null 2>&1 || true
            fi
        else
            _user_clean_dir_children "$uhome" "$uid" "$uhome/.cache/uv" "dev" "uv cache (${uname})" 0
            _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/uv" "dev" "uv cache (${uname})" 0
        fi
    fi

    # Poetry (NEVER touch pypoetry/virtualenvs!)
    _user_clean_dir_children "$uhome" "$uid" "$uhome/.cache/poetry" "dev" "Poetry cache (${uname})" 0
    _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/pypoetry/artifacts" "dev" "Poetry artifacts (${uname})" 0
    _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/pypoetry/cache" "dev" "Poetry cache (${uname})" 0
    _user_clean_dir_children "$uhome" "$uid" "$uhome/.cache/ruff" "dev" "Ruff cache (${uname})" 0
    _user_clean_dir_children "$uhome" "$uid" "$uhome/.cache/mypy" "dev" "MyPy cache (${uname})" 0
    _user_clean_dir_children "$uhome" "$uid" "$uhome/.pytest_cache" "dev" "Pytest cache (${uname})" 0

    # Go (use go clean; never blind rm -rf on read-only ~/go/pkg/mod)
    if ! process_is_running "go" && ! process_is_running "gopls"; then
        if command -v go >/dev/null 2>&1; then
            if [[ "${CFG_DRY_RUN:-0}" == "1" ]]; then
                log_info "DEV" "[DRY-RUN] Would run go clean -cache / -modcache for ${uname}"
            else
                GOTOOLCHAIN=local run_as_user "$uname" "$uid" 60 go clean -cache >/dev/null 2>&1 || true
                GOTOOLCHAIN=local GOFLAGS=-modcacherw run_as_user "$uname" "$uid" 120 go clean -modcache >/dev/null 2>&1 || true
            fi
        else
            _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/go-build" "dev" "Go build cache (${uname})" 0
        fi
    fi

    # Rust / Cargo (ONLY registry/cache & rustup downloads/tmp; NEVER bin, config.toml, credentials.toml, registry/src, toolchains!)
    if ! process_is_running "cargo" && ! process_is_running "rustc" && ! process_is_running "rustup"; then
        _user_clean_dir_children "$uhome" "$uid" "$uhome/.cargo/registry/cache" "dev" "Cargo registry cache (${uname})" 0
        _user_clean_dir_children "$uhome" "$uid" "$uhome/.rustup/downloads" "dev" "Rustup downloads (${uname})" 0
        _user_clean_dir_children "$uhome" "$uid" "$uhome/.rustup/tmp" "dev" "Rustup temp (${uname})" 0
    fi
}

_dev_user_jvm_mobile_php_docker() {
    local uname="$1" uid="$2" uhome="$3"
    local age_days="${CFG_MIN_AGE_DAYS:-7}"

    # Gradle (never gradle.properties)
    if ! process_is_running "GradleDaemon" && ! process_is_running "org.gradle.launcher"; then
        _user_clean_dir_children "$uhome" "$uid" "$uhome/.gradle/caches" "dev" "Gradle caches (${uname})" 0
        _user_clean_dir_children "$uhome" "$uid" "$uhome/.gradle/daemon" "dev" "Gradle daemon logs (${uname})" 0
        _user_clean_dir_children "$uhome" "$uid" "$uhome/.gradle/wrapper/dists" "dev" "Gradle wrapper dists (${uname})" 0
    fi

    # Maven (age-gated to protect freshly built local mvn install artifacts)
    _user_clean_dir_children "$uhome" "$uid" "$uhome/.m2/repository" "dev" "Maven repository cache (${uname})" "$age_days"

    # CocoaPods & PHP Composer
    _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/CocoaPods" "dev" "CocoaPods cache (${uname})" 0
    if [[ "${CFG_DRY_RUN:-0}" != "1" ]] && command -v composer >/dev/null 2>&1; then
        run_as_user "$uname" "$uid" 30 composer clear-cache >/dev/null 2>&1 || true
    fi
    _user_clean_dir_children "$uhome" "$uid" "$uhome/.composer/cache" "dev" "Composer cache (${uname})" 0
    _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/composer" "dev" "Composer cache (${uname})" 0

    # Docker (ONLY if docker info succeeds without launching Docker Desktop)
    if command -v docker >/dev/null 2>&1; then
        if run_as_user "$uname" "$uid" 10 docker info >/dev/null 2>&1; then
            if [[ "${CFG_DRY_RUN:-0}" == "1" ]]; then
                log_info "DEV" "[DRY-RUN] Would run docker image prune -f and docker builder prune --filter until=168h for ${uname}"
                record_task_outcome APPLIED "DEV" "[DRY-RUN] Docker prune preview for ${uname}"
            else
                local img_out="" bld_out="" img_rc=0 bld_rc=0
                img_out=$(run_as_user "$uname" "$uid" 120 docker image prune -f 2>&1) || img_rc=$?
                bld_out=$(run_as_user "$uname" "$uid" 120 docker builder prune -f --filter until=168h 2>&1) || bld_rc=$?
                local doc_kb=0
                local ikb bkb
                ikb=$(_dev_parse_docker_reclaimed_kb "$img_out")
                bkb=$(_dev_parse_docker_reclaimed_kb "$bld_out")
                [[ "$ikb" =~ ^[0-9]+$ ]] && doc_kb=$((doc_kb + ikb))
                [[ "$bkb" =~ ^[0-9]+$ ]] && doc_kb=$((doc_kb + bkb))
                if [[ $img_rc -eq 0 || $bld_rc -eq 0 ]]; then
                    record_reclaimed_kb "dev" "$doc_kb" 0
                    record_task_outcome APPLIED "DEV" "Docker dangling/builder prune for ${uname} ($(bytes_to_human_kb "$doc_kb"))"
                else
                    record_warning "DEV" "Docker prune failed for ${uname} (image_rc=${img_rc}, builder_rc=${bld_rc})"
                fi
            fi
        fi
    fi
    _user_clean_dir_children "$uhome" "$uid" "$uhome/.docker/buildx/cache" "dev" "Docker BuildX cache (${uname})" 0
}

_dev_user_ai_mcp_frontend() {
    local uname="$1" uid="$2" uhome="$3"
    local age_days="${CFG_MIN_AGE_DAYS:-7}"

    # Playwright MCP profile caches (preserve cookies/sessions)
    local mcp_root="$uhome/Library/Caches/ms-playwright-mcp"
    if _user_dir_is_physical "$uhome" "$mcp_root"; then
        local prof leaf
        for prof in "$mcp_root"/mcp-*; do
            [[ -d "$prof" && ! -L "$prof" ]] || continue
            for leaf in "Cache" "Code Cache" "GPUCache" "DawnGraphiteCache" "DawnWebGPUCache"; do
                _user_clean_dir_children "$uhome" "$uid" "$prof/Default/$leaf" "dev" "Playwright MCP cache (${uname})" 0
            done
        done
    fi

    # Chrome DevTools MCP & Puppeteer caches
    if ! process_is_running "chrome-devtools-mcp"; then
        local cdp_prof="$uhome/.cache/chrome-devtools-mcp/chrome-profile"
        local leaf
        for leaf in "Cache" "Code Cache" "GPUCache" "DawnGraphiteCache" "DawnWebGPUCache" "Service Worker/CacheStorage"; do
            _user_clean_dir_children "$uhome" "$uid" "$cdp_prof/Default/$leaf" "dev" "Chrome DevTools MCP cache (${uname})" 0
        done
    fi
    _user_clean_dir_children "$uhome" "$uid" "$uhome/.cache/puppeteer" "dev" "Puppeteer cache (${uname})" 0

    # AI staging/caches (NEVER touch ~/.codex/sessions, ~/.codex/*.sqlite, ~/.claude/projects, ~/.claude/file-history)
    if ! process_is_running "Codex" && ! process_is_running "codex"; then
        _user_clean_dir_children "$uhome" "$uid" "$uhome/.codex/.tmp/bundled-marketplaces" "dev" "Codex staging (${uname})" "$age_days"
        _user_clean_dir_children "$uhome" "$uid" "$uhome/.codex/.tmp/marketplaces/.staging" "dev" "Codex staging (${uname})" "$age_days"
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/com.openai.codex/org.sparkle-project.Sparkle/Installation" "dev" "Codex update staging (${uname})" "$age_days"
    fi
    if ! process_is_running "Claude" && ! process_is_running "claude"; then
        _user_clean_dir_children "$uhome" "$uid" "$uhome/.claude/downloads" "dev" "Claude downloads (${uname})" "$age_days"
        _user_clean_dir_children "$uhome" "$uid" "$uhome/.cache/claude/staging" "dev" "Claude staging (${uname})" "$age_days"
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/claude-cli-nodejs" "dev" "Claude MCP logs (${uname})" "$age_days"
    fi
    _user_clean_dir_children "$uhome" "$uid" "$uhome/.cache/opencode" "dev" "OpenCode cache (${uname})" 0

    # Frontend build caches
    if ! process_is_running "tsserver" && ! process_is_running "typescript-language-server"; then
        _user_clean_dir_children "$uhome" "$uid" "$uhome/.cache/typescript" "dev" "TypeScript cache (${uname})" 0
        _user_clean_dir_children "$uhome" "$uid" "$uhome/Library/Caches/typescript" "dev" "TypeScript cache (${uname})" 0
    fi
    local fe_dir
    for fe_dir in \
        "$uhome/.turbo/cache" \
        "$uhome/.vite/cache" \
        "$uhome/.cache/vite" \
        "$uhome/.parcel-cache" \
        "$uhome/.cache/eslint" \
        "$uhome/.cache/prettier" \
        "$uhome/.cache/pre-commit"; do
        _user_clean_dir_children "$uhome" "$uid" "$fe_dir" "dev" "Frontend tool cache (${uname})" 0
    done
}

run_developer_cleanup_for_user() {
    local uname="$1"
    local uid="$2"
    local uhome="$3"

    if [[ "${CFG_CLEAN_DEV_CACHES:-0}" != "1" && "${CFG_CLEAN_DEV_SAFE_SUBSET:-0}" != "1" ]]; then
        return 0
    fi

    _dev_user_safe_subset "$uname" "$uid" "$uhome"

    if [[ "${CFG_CLEAN_DEV_CACHES:-0}" == "1" ]]; then
        is_budget_exceeded || _dev_user_xcode_and_simulators "$uname" "$uid" "$uhome"
        is_budget_exceeded || _dev_user_js_tools "$uname" "$uid" "$uhome"
        is_budget_exceeded || _dev_user_python_go_rust "$uname" "$uid" "$uhome"
        is_budget_exceeded || _dev_user_jvm_mobile_php_docker "$uname" "$uid" "$uhome"
        is_budget_exceeded || _dev_user_ai_mcp_frontend "$uname" "$uid" "$uhome"
    fi
}

# === MODULE: 70_optimize_maintenance.sh ===
# 70_optimize_maintenance.sh — System maintenance tasks & read-only audits.
# Uses a strict static command catalog (no dynamic eval or command interpolation)
# adapted from tw93/Mole and Vervain patterns for headless Datto RMM execution.
#
# Copyright (C) 2026 Datto RMM macOS Maintenance contributors
# SPDX-License-Identifier: GPL-3.0-or-later

# Check whether an absolute path pointing under /Volumes/<name> refers to a
# currently mounted volume. Unmounted /Volumes/* paths are not reported broken.
_maint_launch_volume_mounted() {
    local target_path="${1:-}"
    case "$target_path" in
        /Volumes/*)
            local vol="${target_path#/Volumes/}"
            vol="${vol%%/*}"
            [[ -n "$vol" && -d "$(rmm_path "/Volumes/${vol}")" ]]
            ;;
        *)
            return 0
            ;;
    esac
}

# Flush macOS DNS cache via dscacheutil and SIGHUP mDNSResponder.
# Skips automatically when an active VPN interface is detected and skipDnsOnVpn=true
# so VPN clients watching DNS changes do not drop and reconnect tunnels.
maint_flush_dns() {
    if [[ "${CFG_FLUSH_DNS:-0}" != "1" ]]; then
        record_task_outcome SKIPPED "MAINT" "DNS flush disabled by profile/configuration"
        return 0
    fi

    if [[ "${CFG_SKIP_DNS_ON_VPN:-1}" == "1" && "${HOST_VPN_ACTIVE:-1}" == "0" ]]; then
        record_task_outcome SKIPPED "MAINT" "DNS flush skipped (active VPN)"
        return 0
    fi

    if [[ "${CFG_DRY_RUN:-0}" == "1" ]]; then
        log_info "MAINT" "[DRY-RUN] Would flush DNS cache (dscacheutil -flushcache && killall -HUP mDNSResponder)"
        record_task_outcome SKIPPED "MAINT" "DNS flush skipped in dry-run mode"
        return 0
    fi

    if ! command -v dscacheutil >/dev/null 2>&1; then
        record_task_outcome UNAVAILABLE "MAINT" "dscacheutil command not found"
        return 0
    fi

    local rc=0
    run_with_timeout 15 dscacheutil -flushcache >/dev/null 2>&1 || rc=$?
    if [[ $rc -ne 0 ]]; then
        record_warning "MAINT" "dscacheutil -flushcache failed (exit=${rc})"
        record_task_outcome FAILED "MAINT" "DNS flush failed at dscacheutil (exit=${rc})"
        return 0
    fi

    if ! command -v killall >/dev/null 2>&1; then
        record_warning "MAINT" "killall command not found; mDNSResponder not signaled"
        record_task_outcome FAILED "MAINT" "killall command not found for mDNSResponder signal"
        return 0
    fi

    local mdns_rc=0
    run_with_timeout 10 killall -HUP mDNSResponder >/dev/null 2>&1 || mdns_rc=$?
    if [[ $mdns_rc -eq 0 ]]; then
        record_task_outcome APPLIED "MAINT" "DNS cache flushed (dscacheutil + mDNSResponder)"
    else
        record_warning "MAINT" "killall -HUP mDNSResponder failed (exit=${mdns_rc})"
        record_task_outcome FAILED "MAINT" "mDNSResponder SIGHUP failed (exit=${mdns_rc})"
    fi
}

# Refresh QuickLook thumbnail cache non-disruptively.
# Intentionally does NOT restart Finder or Dock in headless RMM sessions.
maint_refresh_quicklook_and_icons() {
    if [[ "${CFG_REBUILD_CACHES_LS:-0}" != "1" ]]; then
        record_task_outcome SKIPPED "MAINT" "QuickLook cache refresh disabled by profile/configuration"
        return 0
    fi

    if [[ "${CFG_DRY_RUN:-0}" == "1" ]]; then
        log_info "MAINT" "[DRY-RUN] Would refresh QuickLook thumbnail cache (qlmanage -r cache)"
        record_task_outcome SKIPPED "MAINT" "QuickLook cache refresh skipped in dry-run mode"
        return 0
    fi

    if ! command -v qlmanage >/dev/null 2>&1; then
        record_task_outcome UNAVAILABLE "MAINT" "qlmanage command not found"
        return 0
    fi

    local rc=0
    run_with_timeout 30 qlmanage -r cache >/dev/null 2>&1 || rc=$?
    if [[ $rc -eq 0 ]]; then
        record_task_outcome APPLIED "MAINT" "QuickLook cache refreshed (qlmanage -r cache)"
    else
        record_warning "MAINT" "qlmanage -r cache failed (exit=${rc})"
        record_task_outcome FAILED "MAINT" "QuickLook cache refresh failed (exit=${rc})"
    fi
}

# Garbage-collect stale entries in the LaunchServices database.
# Never passes -kill (removed in macOS 26 Tahoe); always uses -gc.
maint_launchservices_gc() {
    if [[ "${CFG_REBUILD_CACHES_LS:-0}" != "1" ]]; then
        record_task_outcome SKIPPED "MAINT" "LaunchServices GC disabled by profile/configuration"
        return 0
    fi

    local lsregister_bin=""
    if declare -F get_lsregister_path >/dev/null 2>&1; then
        lsregister_bin=$(get_lsregister_path 2>/dev/null || true)
    fi

    if [[ -z "$lsregister_bin" || ! -x "$lsregister_bin" ]]; then
        record_task_outcome UNAVAILABLE "MAINT" "lsregister binary not found"
        return 0
    fi

    if [[ "${CFG_DRY_RUN:-0}" == "1" ]]; then
        log_info "MAINT" "[DRY-RUN] Would run LaunchServices garbage collection (${lsregister_bin} -gc)"
        record_task_outcome SKIPPED "MAINT" "LaunchServices GC skipped in dry-run mode"
        return 0
    fi

    local rc=0
    run_with_timeout 30 "$lsregister_bin" -gc >/dev/null 2>&1 || rc=$?
    if [[ $rc -eq 0 ]]; then
        record_task_outcome APPLIED "MAINT" "LaunchServices database garbage collected (-gc)"
    else
        record_warning "MAINT" "lsregister -gc failed (exit=${rc})"
        record_task_outcome FAILED "MAINT" "LaunchServices GC failed (exit=${rc})"
    fi
}

# Run legacy periodic daily/weekly/monthly scripts on macOS 11-15 when stale (>= 7 days).
# Reports UNAVAILABLE cleanly on macOS 26+ Tahoe where periodic was removed.
maint_legacy_periodic() {
    if [[ "${CFG_REBUILD_CACHES_LS:-0}" != "1" ]]; then
        record_task_outcome SKIPPED "MAINT" "Periodic maintenance disabled by profile/configuration"
        return 0
    fi

    if ! command -v periodic >/dev/null 2>&1; then
        record_task_outcome UNAVAILABLE "MAINT" "periodic command not present (removed in macOS 26+)"
        return 0
    fi

    local daily_log
    daily_log="$(rmm_path "/var/log/daily.out")"
    if [[ ! -f "$daily_log" ]]; then
        local private_daily_log
        private_daily_log="$(rmm_path "/private/var/log/daily.out")"
        if [[ -f "$private_daily_log" ]]; then
            daily_log="$private_daily_log"
        fi
    fi

    local stale_seconds=$((7 * 86400))
    if [[ -f "$daily_log" ]]; then
        local last_mod=0
        local now_epoch=0
        last_mod=$(get_file_mtime "$daily_log" 2>/dev/null || echo 0)
        now_epoch=$(get_epoch_seconds 2>/dev/null || echo 0)
        if [[ "$last_mod" =~ ^[0-9]+$ && "$now_epoch" =~ ^[0-9]+$ && "$last_mod" -gt 0 && "$now_epoch" -ge "$last_mod" ]]; then
            local age_seconds=$((now_epoch - last_mod))
            if [[ $age_seconds -lt $stale_seconds ]]; then
                local age_days=$((age_seconds / 86400))
                record_task_outcome UNCHANGED "MAINT" "Periodic maintenance current (daily.out ${age_days}d old)"
                return 0
            fi
        fi
    fi

    if [[ "${CFG_DRY_RUN:-0}" == "1" ]]; then
        log_info "MAINT" "[DRY-RUN] Would run periodic daily weekly monthly"
        record_task_outcome SKIPPED "MAINT" "Periodic maintenance skipped in dry-run mode"
        return 0
    fi

    local rc=0
    run_with_timeout 120 periodic daily weekly monthly >/dev/null 2>&1 || rc=$?
    if [[ $rc -eq 0 ]]; then
        record_task_outcome APPLIED "MAINT" "Periodic daily/weekly/monthly scripts completed"
    else
        record_warning "MAINT" "periodic daily weekly monthly failed (exit=${rc})"
        record_task_outcome FAILED "MAINT" "Periodic maintenance failed (exit=${rc})"
    fi
}

# Read-only audit of system and target-user LaunchAgents / LaunchDaemons plists.
# Lints syntax via plutil (when present) and flags missing absolute executables.
# Strictly read-only: never removes or unloads any LaunchItem plist.
maint_audit_launch_items_and_plists() {
    local -a audit_dirs=()
    audit_dirs+=("$(rmm_path "/Library/LaunchAgents")")
    audit_dirs+=("$(rmm_path "/Library/LaunchDaemons")")

    if declare -p TARGET_USER_LIST >/dev/null 2>&1 && [[ ${#TARGET_USER_LIST[@]} -gt 0 ]]; then
        local user_entry uhome
        for user_entry in "${TARGET_USER_LIST[@]}"; do
            uhome="${user_entry#*:*:}"
            if [[ -n "$uhome" && "$uhome" != "$user_entry" ]]; then
                audit_dirs+=("${uhome}/Library/LaunchAgents")
            fi
        done
    fi

    local has_plutil=0
    if command -v plutil >/dev/null 2>&1; then
        has_plutil=1
    fi

    local scanned=0
    local findings=0
    local dir plist_path

    if [[ ${#audit_dirs[@]} -gt 0 ]]; then
        for dir in "${audit_dirs[@]}"; do
            [[ -d "$dir" && ! -L "$dir" ]] || continue
            while IFS= read -r -d '' plist_path; do
                [[ -f "$plist_path" && ! -L "$plist_path" ]] || continue
                scanned=$((scanned + 1))

                if [[ $has_plutil -eq 0 ]]; then
                    continue
                fi

                local lint_rc=0
                run_with_timeout 5 plutil -lint "$plist_path" >/dev/null 2>&1 || lint_rc=$?
                if [[ $lint_rc -ne 0 ]]; then
                    findings=$((findings + 1))
                    log_warn "MAINT" "Malformed LaunchItem plist (plutil -lint exit=${lint_rc}): $(rmm_strip_test_root "$plist_path")"
                    continue
                fi

                local program_path=""
                program_path=$(run_with_timeout 5 plutil -extract Program raw -o - "$plist_path" 2>/dev/null || true)
                if [[ -z "$program_path" ]]; then
                    program_path=$(run_with_timeout 5 plutil -extract ProgramArguments.0 raw -o - "$plist_path" 2>/dev/null || true)
                fi
                program_path="${program_path%%$'\n'*}"
                program_path="${program_path%%$'\r'*}"

                if [[ -n "$program_path" && "$program_path" == /* ]]; then
                    if ! _maint_launch_volume_mounted "$program_path"; then
                        continue
                    fi
                    local resolved_prog
                    resolved_prog="$(rmm_path "$program_path")"
                    if [[ ! -e "$resolved_prog" ]]; then
                        if [[ "${RMM_TEST_MODE:-0}" == "1" && ( "$program_path" == /bin/* || "$program_path" == /usr/bin/* ) && -e "$program_path" ]]; then
                            continue
                        fi
                        findings=$((findings + 1))
                        log_warn "MAINT" "LaunchItem missing executable '${program_path}': $(rmm_strip_test_root "$plist_path")"
                    fi
                fi
            done < <(find -P "$dir" -maxdepth 1 -type f -name '*.plist' -print0 2>/dev/null)
        done
    fi

    if [[ $has_plutil -eq 0 ]]; then
        if [[ $scanned -gt 0 ]]; then
            record_task_outcome UNAVAILABLE "MAINT" "plutil unavailable; found ${scanned} LaunchItem plist(s) without lint"
        else
            record_task_outcome UNCHANGED "MAINT" "LaunchItems audit complete (0 plists found)"
        fi
        return 0
    fi

    record_task_outcome UNCHANGED "MAINT" "LaunchItems audit complete (${scanned} plist(s) checked, ${findings} finding(s); read-only)"
}

# Read-only Spotlight indexing status check.
maint_audit_spotlight_and_snapshots() {
    if ! command -v mdutil >/dev/null 2>&1; then
        record_task_outcome UNAVAILABLE "MAINT" "mdutil command not found"
        return 0
    fi

    local root_vol
    root_vol="$(rmm_path "/")"
    local md_out=""
    local md_rc=0
    md_out=$(run_with_timeout 15 mdutil -s "$root_vol" 2>&1) || md_rc=$?

    if [[ $md_rc -ne 0 ]]; then
        record_warning "MAINT" "Spotlight status check failed (mdutil -s exit=${md_rc})"
        record_task_outcome FAILED "MAINT" "Spotlight status probe failed (exit=${md_rc})"
        return 0
    fi

    local summary_line
    summary_line=$(printf '%s' "$md_out" | tr '\r\n' '  ' | sed 's/[[:space:]]\+/ /g; s/^ //; s/ $//')
    log_info "MAINT" "Spotlight status (${root_vol}): ${summary_line:-ok}"
    record_task_outcome UNCHANGED "MAINT" "Spotlight audit complete (read-only)"
}

# Opt-in heavy task: reset macOS font registration databases via atsutil.
maint_reset_font_cache() {
    if [[ "${CFG_RESET_FONT_CACHE:-0}" != "1" ]]; then
        record_task_outcome SKIPPED "MAINT" "Font cache reset not enabled (resetFontCache=false)"
        return 0
    fi

    if [[ "${CFG_DRY_RUN:-0}" == "1" ]]; then
        log_info "MAINT" "[DRY-RUN] Would reset font cache (atsutil databases -remove && atsutil server -shutdown && atsutil server -ping)"
        record_task_outcome SKIPPED "MAINT" "Font cache reset skipped in dry-run mode"
        return 0
    fi

    if ! command -v atsutil >/dev/null 2>&1; then
        record_task_outcome UNAVAILABLE "MAINT" "atsutil command not found"
        return 0
    fi

    local rc=0
    run_with_timeout 30 atsutil databases -remove >/dev/null 2>&1 || rc=$?
    if [[ $rc -ne 0 ]]; then
        record_warning "MAINT" "atsutil databases -remove failed (exit=${rc})"
        record_task_outcome FAILED "MAINT" "Font cache reset failed at databases -remove (exit=${rc})"
        return 0
    fi

    run_with_timeout 15 atsutil server -shutdown >/dev/null 2>&1 || rc=$?
    if [[ $rc -ne 0 ]]; then
        record_warning "MAINT" "atsutil server -shutdown failed (exit=${rc})"
        record_task_outcome FAILED "MAINT" "Font cache reset failed at server -shutdown (exit=${rc})"
        return 0
    fi

    run_with_timeout 15 atsutil server -ping >/dev/null 2>&1 || rc=$?
    if [[ $rc -ne 0 ]]; then
        record_warning "MAINT" "atsutil server -ping failed (exit=${rc})"
        record_task_outcome FAILED "MAINT" "Font cache reset failed at server -ping (exit=${rc})"
        return 0
    fi

    record_task_outcome APPLIED "MAINT" "Font cache reset via atsutil"
}

# Opt-in heavy task: flush inactive disk cache memory via /usr/sbin/purge.
maint_purge_memory() {
    if [[ "${CFG_PURGE_MEMORY:-0}" != "1" ]]; then
        record_task_outcome SKIPPED "MAINT" "Memory purge not enabled (purgeMemory=false)"
        return 0
    fi

    if [[ "${CFG_DRY_RUN:-0}" == "1" ]]; then
        log_info "MAINT" "[DRY-RUN] Would purge inactive memory cache (purge)"
        record_task_outcome SKIPPED "MAINT" "Memory purge skipped in dry-run mode"
        return 0
    fi

    local purge_bin=""
    if [[ "${RMM_TEST_MODE:-0}" == "1" ]]; then
        purge_bin=$(command -v purge 2>/dev/null || true)
    elif [[ -x "/usr/sbin/purge" ]]; then
        purge_bin="/usr/sbin/purge"
    else
        purge_bin=$(command -v purge 2>/dev/null || true)
    fi

    if [[ -z "$purge_bin" || ! -x "$purge_bin" ]]; then
        record_task_outcome UNAVAILABLE "MAINT" "purge binary not found"
        return 0
    fi

    local rc=0
    run_with_timeout 60 "$purge_bin" >/dev/null 2>&1 || rc=$?
    if [[ $rc -eq 0 ]]; then
        record_task_outcome APPLIED "MAINT" "Inactive disk cache memory purged"
    else
        record_warning "MAINT" "purge failed (exit=${rc})"
        record_task_outcome FAILED "MAINT" "Memory purge failed (exit=${rc})"
    fi
}

# Opt-in heavy task: verify APFS root volume integrity via diskutil.
# Caveat: diskutil verifyVolume triggers kernel-level I/O that cannot be
# interrupted by SIGKILL on severely inconsistent APFS volumes, which can
# freeze I/O until completion. Refuses execution when running on battery power.
maint_verify_disk_volume() {
    if [[ "${CFG_VERIFY_DISK_VOLUME:-0}" != "1" ]]; then
        record_task_outcome SKIPPED "MAINT" "Disk volume verification not enabled (verifyDiskVolume=false)"
        return 0
    fi

    if [[ "${CFG_DRY_RUN:-0}" == "1" ]]; then
        log_info "MAINT" "[DRY-RUN] Would verify root volume integrity (diskutil verifyVolume)"
        record_task_outcome SKIPPED "MAINT" "Disk volume verification skipped in dry-run mode"
        return 0
    fi

    if [[ "${HOST_AC_POWER:-1}" -ne 0 ]]; then
        record_task_outcome SKIPPED "MAINT" "Disk volume verification skipped (on battery power)"
        return 0
    fi

    if ! command -v diskutil >/dev/null 2>&1; then
        record_task_outcome UNAVAILABLE "MAINT" "diskutil command not found"
        return 0
    fi

    local root_vol
    root_vol="$(rmm_path "/")"
    log_info "MAINT" "Verifying volume ${root_vol} via diskutil verifyVolume (kernel I/O may block signals)"

    local verify_out=""
    local verify_rc=0
    verify_out=$(run_with_timeout 180 diskutil verifyVolume "$root_vol" 2>&1) || verify_rc=$?

    if [[ $verify_rc -eq 124 ]]; then
        record_warning "MAINT" "diskutil verifyVolume timed out after 180s"
        record_task_outcome FAILED "MAINT" "Disk volume verification timed out"
    elif [[ $verify_rc -ne 0 ]]; then
        record_warning "MAINT" "diskutil verifyVolume failed (exit=${verify_rc})"
        record_task_outcome FAILED "MAINT" "Disk volume verification failed (exit=${verify_rc})"
    elif printf '%s' "$verify_out" | grep -qiE 'appears to be OK|volume appears to be ok|finished filesystem verification'; then
        record_task_outcome UNCHANGED "MAINT" "Disk volume verified OK"
    elif printf '%s' "$verify_out" | grep -qiE 'error|corrupt|invalid'; then
        record_warning "MAINT" "Disk volume verification detected issues; inspect with diskutil"
        record_task_outcome FAILED "MAINT" "Disk volume verification reported errors"
    else
        record_task_outcome UNCHANGED "MAINT" "Disk volume verification completed"
    fi
}

# Entrypoint for Phase 4 system optimization & read-only audits.
run_system_maintenance() {
    log_info "MAINT" "Starting system maintenance and read-only audits"

    if is_budget_exceeded; then
        record_warning "MAINT" "Runtime budget exceeded before system maintenance; skipping"
        return 0
    fi

    maint_flush_dns
    maint_refresh_quicklook_and_icons
    maint_launchservices_gc
    maint_legacy_periodic
    maint_audit_launch_items_and_plists
    maint_audit_spotlight_and_snapshots

    if is_budget_exceeded; then
        record_warning "MAINT" "Runtime budget exceeded before opt-in maintenance tasks; skipping remaining"
        return 0
    fi

    maint_reset_font_cache
    maint_purge_memory
    maint_verify_disk_volume
}

# === MODULE: 80_datto_reporting.sh ===
# 80_datto_reporting.sh — Datto RMM UDF atomic reporting and final summary output.
# Pure Bash 3.2 XML escaping and atomic mktemp+mv updates for Mono values.xml.
#
# Copyright (C) 2026 Datto RMM macOS Maintenance contributors
# SPDX-License-Identifier: GPL-3.0-or-later

# Escape XML special characters (&, <, >, ", ') using pure Bash 3.2 parameter
# expansion. Temporarily disables Bash 5.2 patsub_replacement if active so literal
# '&' in &amp;/&lt;/&gt;/&quot;/&apos; behaves identically on Bash 3.2 and 5.x.
xml_escape() {
    local s="${1:-}"
    local patsub_was_on=0
    if shopt -q patsub_replacement 2>/dev/null; then
        patsub_was_on=1
        shopt -u patsub_replacement 2>/dev/null || true
    fi

    local dq='"'
    local sq="'"
    s="${s//&/&amp;}"
    s="${s//</&lt;}"
    s="${s//>/&gt;}"
    s="${s//$dq/&quot;}"
    s="${s//$sq/&apos;}"

    if [[ $patsub_was_on -eq 1 ]]; then
        shopt -s patsub_replacement 2>/dev/null || true
    fi

    printf '%s' "$s"
}

# Locate Datto RMM Mono registry values.xml path.
_find_datto_values_xml() {
    if [[ -n "${DATTO_UDF_XML_PATH:-}" ]]; then
        printf '%s' "$DATTO_UDF_XML_PATH"
        return 0
    fi

    local candidate=""
    local reg_dir
    for reg_dir in \
        "$(rmm_path "/var/root/.mono/registry")" \
        "$(rmm_path "/private/var/root/.mono/registry")"; do
        [[ -d "$reg_dir" ]] || continue
        candidate=$(find "$reg_dir" -name "values.xml" -type f 2>/dev/null | head -n 1 || true)
        if [[ -n "$candidate" ]]; then
            printf '%s' "$candidate"
            return 0
        fi
    done
    return 1
}

# Atomically write a summary string into Datto RMM UDF slot 2..300.
# Slot 1 is reserved by Datto Ransomware Detection and is never written.
write_datto_udf() {
    if [[ -z "${CFG_UDF_SLOT:-}" ]]; then
        return 0
    fi

    if [[ ! "${CFG_UDF_SLOT}" =~ ^[0-9]+$ ]]; then
        record_warning "UDF" "Invalid Datto UDF slot '${CFG_UDF_SLOT}' (must be integer 2-300); skipping UDF write"
        return 0
    fi

    local slot=$((10#${CFG_UDF_SLOT}))
    if [[ $slot -lt 2 || $slot -gt 300 ]]; then
        record_warning "UDF" "Refusing Datto UDF slot ${slot} (allowed range: 2-300; slot 1 is reserved); skipping UDF write"
        return 0
    fi

    local tracked_kb=$((
        ${RECLAIMED_SYSTEM_KB:-0} +
        ${RECLAIMED_USERS_KB:-0} +
        ${RECLAIMED_BROWSERS_KB:-0} +
        ${RECLAIMED_APPS_KB:-0} +
        ${RECLAIMED_DEV_KB:-0} +
        ${RECLAIMED_TRASH_KB:-0}
    ))
    local tracked_human
    tracked_human=$(bytes_to_human_kb "$tracked_kb")

    local free_after_kb="${DISK_FREE_AFTER_KB:-}"
    if [[ -z "$free_after_kb" ]]; then
        free_after_kb=$(get_free_space_kb 2>/dev/null || echo 0)
    fi
    local free_after_human
    free_after_human=$(bytes_to_human_kb "${free_after_kb:-0}")

    local status_tag="OK"
    if [[ "${CFG_DRY_RUN:-0}" == "1" ]]; then
        status_tag="DRYRUN"
    elif [[ ${STAT_WARNINGS:-0} -gt 0 || ${STAT_TASKS_FAILED:-0} -gt 0 ]]; then
        status_tag="WARN"
    fi

    local utc_date
    utc_date=$(date -u '+%Y-%m-%d' 2>/dev/null || echo "unknown")

    local value
    value="${status_tag} ${utc_date} | macOS ${HOST_OS_VERSION:-unknown} ${HOST_ARCH_HW:-unknown} | ${CFG_PROFILE_LABEL:-Unknown} | Freed ${tracked_human} | Free ${free_after_human} | Warn ${STAT_WARNINGS:-0}"
    value="${value:0:255}"

    if [[ "${CFG_DRY_RUN:-0}" == "1" ]]; then
        log_info "UDF" "[DRY-RUN] Would write Datto UDF slot ${slot}: ${value}"
        return 0
    fi

    local xml_path=""
    xml_path=$(_find_datto_values_xml 2>/dev/null || true)
    if [[ -z "$xml_path" || ! -f "$xml_path" ]]; then
        record_warning "UDF" "Datto values.xml not found; skipping UDF write"
        return 0
    fi

    if [[ -L "$xml_path" ]]; then
        record_warning "UDF" "Refusing symlinked Datto values.xml path: ${xml_path}"
        return 0
    fi

    local xml_dir
    xml_dir=$(dirname "$xml_path")
    if [[ ! -d "$xml_dir" || ! -w "$xml_dir" ]]; then
        record_warning "UDF" "Datto values.xml parent directory is not writable: ${xml_dir}"
        return 0
    fi

    local tmp_file=""
    tmp_file=$(mktemp "${xml_dir}/.values.xml.XXXXXX" 2>/dev/null || true)
    if [[ -z "$tmp_file" || ! -f "$tmp_file" ]]; then
        record_warning "UDF" "Failed to create temporary file in ${xml_dir}; skipping UDF write"
        return 0
    fi

    local dq='"'
    local sq="'"
    local escaped_value
    escaped_value=$(xml_escape "$value")
    local new_entry="  <value name=${dq}Custom${slot}${dq} type=${dq}string${dq}>${escaped_value}</value>"

    local inserted=0
    local line=""
    local re_val='<value[[:space:]]'
    local match_dq="name=${dq}Custom${slot}${dq}"
    local match_sq="name=${sq}Custom${slot}${sq}"

    if ! {
        while IFS= read -r line || [[ -n "$line" ]]; do
            line="${line%$'\r'}"
            if [[ "$line" =~ $re_val ]] && [[ "$line" == *"$match_dq"* || "$line" == *"$match_sq"* ]]; then
                continue
            fi

            if [[ $inserted -eq 0 && "$line" == *"</values>"* ]]; then
                local leading_trimmed="${line#"${line%%[![:space:]]*}"}"
                if [[ "$leading_trimmed" == "</values>"* ]]; then
                    printf '%s\n' "$new_entry"
                    printf '%s\n' "$line"
                else
                    local before_close="${line%%</values>*}"
                    local after_close="${line#"$before_close"}"
                    printf '%s\n' "$before_close"
                    printf '%s\n' "$new_entry"
                    printf '%s\n' "$after_close"
                fi
                inserted=1
                continue
            fi

            printf '%s\n' "$line"
        done < "$xml_path"
    } > "$tmp_file"; then
        rm -f "$tmp_file" 2>/dev/null || true
        record_warning "UDF" "Failed to write updated XML content to temporary file"
        return 0
    fi

    if [[ $inserted -eq 0 ]]; then
        rm -f "$tmp_file" 2>/dev/null || true
        record_warning "UDF" "Datto values.xml missing </values> closing tag; aborting UDF write safely"
        return 0
    fi

    if declare -F get_file_mode >/dev/null 2>&1; then
        local orig_mode=""
        orig_mode=$(get_file_mode "$xml_path" 2>/dev/null || true)
        if [[ "$orig_mode" =~ ^[0-7]{3,4}$ ]]; then
            chmod "$orig_mode" "$tmp_file" 2>/dev/null || true
        fi
    fi

    if mv -f "$tmp_file" "$xml_path" 2>/dev/null; then
        log_info "UDF" "Updated Datto UDF slot ${slot} (Custom${slot}): ${value}"
    else
        rm -f "$tmp_file" 2>/dev/null || true
        record_warning "UDF" "Failed to atomically replace ${xml_path}"
    fi
}

# Print one line of the final summary to StdOut and the local log file (if enabled).
_emit_summary_line() {
    local line="${1:-}"
    printf '%s\n' "$line"
    if [[ "${CFG_WRITE_LOCAL_LOG:-0}" == "1" && -n "${RMM_LOCAL_LOG_FILE:-}" ]]; then
        printf '%s\n' "$line" >> "$RMM_LOCAL_LOG_FILE" 2>/dev/null || true
    fi
}

# Emit plain-text Datto RMM summary block and update UDF if configured.
emit_final_summary() {
    DISK_FREE_AFTER_KB=$(get_free_space_kb 2>/dev/null || echo 0)

    # Run UDF update before rendering the summary so any UDF warnings are
    # reflected in STAT_WARNINGS, WARNING_MESSAGES, and Planned Exit Code.
    write_datto_udf

    local free_before_kb="${DISK_FREE_BEFORE_KB:-0}"
    local free_after_kb="${DISK_FREE_AFTER_KB:-0}"
    local delta_kb=$((free_after_kb - free_before_kb))

    local free_before_human free_after_human delta_human
    free_before_human=$(bytes_to_human_kb "$free_before_kb")
    free_after_human=$(bytes_to_human_kb "$free_after_kb")
    if [[ $delta_kb -ge 0 ]]; then
        delta_human="+$(bytes_to_human_kb "$delta_kb")"
    else
        delta_human="-$(bytes_to_human_kb "$((-delta_kb))")"
    fi

    local sys_kb="${RECLAIMED_SYSTEM_KB:-0}"
    local usr_kb="${RECLAIMED_USERS_KB:-0}"
    local brw_kb="${RECLAIMED_BROWSERS_KB:-0}"
    local app_kb="${RECLAIMED_APPS_KB:-0}"
    local dev_kb="${RECLAIMED_DEV_KB:-0}"
    local trs_kb="${RECLAIMED_TRASH_KB:-0}"
    local tracked_kb=$((sys_kb + usr_kb + brw_kb + app_kb + dev_kb + trs_kb))

    local end_epoch duration_sec=0
    local start_epoch="${RMM_RUN_START_EPOCH:-${RMM_START_EPOCH:-0}}"
    end_epoch=$(get_epoch_seconds 2>/dev/null || echo 0)
    if [[ "$start_epoch" =~ ^[0-9]+$ && "$start_epoch" -gt 0 && "$end_epoch" =~ ^[0-9]+$ && "$end_epoch" -ge "$start_epoch" ]]; then
        duration_sec=$((end_epoch - start_epoch))
    fi

    local mode_label="LIVE"
    if [[ "${CFG_DRY_RUN:-0}" == "1" ]]; then
        mode_label="DRY-RUN"
    fi

    local users_count=0
    local users_names=""
    if declare -p TARGET_USER_LIST >/dev/null 2>&1 && [[ ${#TARGET_USER_LIST[@]} -gt 0 ]]; then
        local u_entry u_name
        for u_entry in "${TARGET_USER_LIST[@]}"; do
            u_name="${u_entry%%:*}"
            users_count=$((users_count + 1))
            if [[ -z "$users_names" ]]; then
                users_names="$u_name"
            else
                users_names="${users_names}, ${u_name}"
            fi
        done
    fi
    local users_display="${users_count}"
    if [[ -n "$users_names" ]]; then
        users_display="${users_count} (${users_names})"
    fi

    local planned_exit=0
    if [[ "${CFG_FAIL_ON_WARNING:-0}" == "1" ]] && [[ ${STAT_WARNINGS:-0} -gt 0 || ${STAT_TASKS_FAILED:-0} -gt 0 ]]; then
        planned_exit=2
    fi

    _emit_summary_line "================================================================"
    _emit_summary_line "Datto RMM macOS Maintenance Summary (v${RMM_SCRIPT_VERSION:-1.0.0})"
    _emit_summary_line "================================================================"
    _emit_summary_line "Host            : ${HOST_NAME:-unknown}"
    _emit_summary_line "OS              : macOS ${HOST_OS_VERSION:-unknown} (${HOST_OS_BUILD:-unknown})"
    _emit_summary_line "Architecture    : ${HOST_ARCH_DESC:-${HOST_ARCH_HW:-unknown}}"
    _emit_summary_line "Profile         : ${CFG_PROFILE_LABEL:-${CFG_PROFILE:-unknown}}"
    _emit_summary_line "Mode            : ${mode_label}"
    _emit_summary_line "Duration        : ${duration_sec}s"
    _emit_summary_line "Full Disk Access: ${HOST_FDA_STATUS:-UNKNOWN}"
    _emit_summary_line "Users Processed : ${users_display}"
    _emit_summary_line "----------------------------------------------------------------"
    _emit_summary_line "Disk Free Before: ${free_before_human}"
    _emit_summary_line "Disk Free After : ${free_after_human} (${delta_human})"
    _emit_summary_line "Tracked Reclaim : $(bytes_to_human_kb "$tracked_kb") (${STAT_ITEMS_REMOVED:-0} item(s))"
    _emit_summary_line "  System        : $(bytes_to_human_kb "$sys_kb")"
    _emit_summary_line "  Users         : $(bytes_to_human_kb "$usr_kb")"
    _emit_summary_line "  Browsers      : $(bytes_to_human_kb "$brw_kb")"
    _emit_summary_line "  Applications  : $(bytes_to_human_kb "$app_kb")"
    _emit_summary_line "  Developer     : $(bytes_to_human_kb "$dev_kb")"
    _emit_summary_line "  Trash         : $(bytes_to_human_kb "$trs_kb")"
    _emit_summary_line "----------------------------------------------------------------"
    _emit_summary_line "Task Outcomes   : Applied=${STAT_TASKS_APPLIED:-0} Unchanged=${STAT_TASKS_UNCHANGED:-0} Skipped=${STAT_TASKS_SKIPPED:-0} Unavailable=${STAT_TASKS_UNAVAILABLE:-0} Failed=${STAT_TASKS_FAILED:-0}"
    _emit_summary_line "Warnings        : ${STAT_WARNINGS:-0}"

    if declare -p WARNING_MESSAGES >/dev/null 2>&1 && [[ ${#WARNING_MESSAGES[@]} -gt 0 ]]; then
        local warn_item
        for warn_item in "${WARNING_MESSAGES[@]}"; do
            _emit_summary_line "  - ${warn_item}"
        done
    fi

    _emit_summary_line "Exit Status     : ${planned_exit}"
    _emit_summary_line "================================================================"
}

# === MODULE: 90_main.sh ===
# 90_main.sh — Entrypoint orchestrator for Datto RMM macOS maintenance.
#
# Copyright (C) 2026 Datto RMM macOS Maintenance contributors
# SPDX-License-Identifier: GPL-3.0-or-later

main() {
    parse_args_and_config "$@" || return $?
    if [[ "${RMM_EXIT_EARLY:-0}" == "1" ]]; then
        return 0
    fi

    init_local_log

    if [[ "${CFG_UDF_SLOT1_WARNING:-0}" == "1" ]]; then
        record_warning "CONFIG" "Refusing udfSlot=1 (reserved by Datto Ransomware Detection); UDF reporting disabled"
    fi

    if [[ "${CFG_DRY_RUN:-0}" != "1" && "$(rmm_euid)" -ne 0 ]]; then
        log_error "MAIN" "Live mode requires root privileges (EUID=0). Use --dry-run or AuditOnly for unprivileged inspection."
        return 1
    fi

    if ! acquire_lock; then
        log_error "MAIN" "Could not acquire execution lock; another maintenance instance may be running."
        return 1
    fi
    trap 'release_lock' EXIT
    trap 'release_lock; exit 130' INT
    trap 'release_lock; exit 143' TERM

    RMM_RUN_START_EPOCH=$(get_epoch_seconds 2>/dev/null || echo 0)
    if [[ -z "${RMM_START_EPOCH:-}" ]]; then
        RMM_START_EPOCH="$RMM_RUN_START_EPOCH"
    fi

    detect_environment
    init_timeout_backend
    run_environment_probes

    DISK_FREE_BEFORE_KB=$(get_free_space_kb 2>/dev/null || echo 0)

    run_system_cleanup
    run_users_and_apps_cleanup
    run_developer_cleanup_system
    run_system_maintenance

    emit_final_summary

    release_lock 2>/dev/null || true

    if [[ "${CFG_FAIL_ON_WARNING:-0}" == "1" ]] && [[ ${STAT_WARNINGS:-0} -gt 0 || ${STAT_TASKS_FAILED:-0} -gt 0 ]]; then
        return 2
    fi
    return 0
}

if [[ "${RMM_SOURCE_ONLY:-0}" != "1" ]]; then
    main "$@"
    exit $?
fi
