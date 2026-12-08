#!/bin/bash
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
