#!/bin/bash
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
