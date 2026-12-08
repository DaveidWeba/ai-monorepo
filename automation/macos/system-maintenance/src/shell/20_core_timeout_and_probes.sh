#!/bin/bash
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
