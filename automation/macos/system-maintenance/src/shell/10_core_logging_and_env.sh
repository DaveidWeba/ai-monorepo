#!/bin/bash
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
