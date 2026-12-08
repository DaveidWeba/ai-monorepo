#!/bin/bash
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
