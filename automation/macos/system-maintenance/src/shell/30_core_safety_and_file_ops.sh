#!/bin/bash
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
