#!/bin/bash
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
