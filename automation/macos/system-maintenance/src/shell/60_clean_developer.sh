#!/bin/bash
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
