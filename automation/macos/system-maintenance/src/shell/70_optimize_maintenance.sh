#!/bin/bash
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
