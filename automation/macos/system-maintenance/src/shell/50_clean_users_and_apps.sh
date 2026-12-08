#!/bin/bash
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
