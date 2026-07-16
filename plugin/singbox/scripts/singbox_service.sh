#!/bin/sh
# singbox network/process lifecycle for ASUSWRT-Merlin.
#
# Safety invariants:
#   * IPv4 LAN forwarded traffic only; no OUTPUT or ip6tables rules.
#   * Only SINGBOX_TCP / SINGBOX_UDP and an owned policy rule/route are changed.
#   * The core is confirmed alive before PREROUTING is attached.
#   * PREROUTING is detached before the core is stopped.
#   * Any startup or watchdog failure is fail-open (direct connection).

umask 077
PATH="/sbin:/bin:/usr/sbin:/usr/bin:${PATH:-}"
export PATH

SB_ROOT=${SB_ROOT:-/koolshare}
SB_DATA_ROOT=${SB_DATA_ROOT:-${SB_ROOT}/singbox}
# Keep runtime ownership state outside /tmp/singbox: Koolshare extracts the
# offline package to that path during install/upgrade.
SB_RUNTIME=${SB_RUNTIME:-/tmp/singbox-runtime}
SB_BIN=${SB_BIN:-${SB_ROOT}/bin/sing-box}
SB_CONFIG=${SB_CONFIG:-${SB_ROOT}/configs/singbox/config.json}
SB_LOG=${SB_LOG:-${SB_RUNTIME}/singbox.log}
SB_CORE_LOG=${SB_CORE_LOG:-/tmp/upload/singbox_core.log}
SB_NODE_IPS_FILE=${SB_NODE_IPS_FILE:-${SB_RUNTIME}/node_ipv4.txt}
SB_CN_CIDRS_FILE=${SB_CN_CIDRS_FILE:-${SB_DATA_ROOT}/rules/geoip-cn.txt}

SB_TCP_PORT=${SB_TCP_PORT:-12345}
SB_UDP_PORT=${SB_UDP_PORT:-12346}
SB_NAT_CHAIN=${SB_NAT_CHAIN:-SINGBOX_TCP}
SB_MANGLE_CHAIN=${SB_MANGLE_CHAIN:-SINGBOX_UDP}
SB_CN_SET=${SB_CN_SET:-singbox_cn}

# One high bit is used so unrelated QoS mark bits are preserved.
SB_MARK=${SB_MARK:-0x40000000}
SB_MARK_MASK=${SB_MARK_MASK:-0x40000000}
SB_ROUTE_TABLE=${SB_ROUTE_TABLE:-233}
SB_RULE_PRIORITY=${SB_RULE_PRIORITY:-11233}

SB_CORE_START_WAIT=${SB_CORE_START_WAIT:-3}
SB_CORE_STOP_WAIT=${SB_CORE_STOP_WAIT:-10}
SB_WATCHDOG_INTERVAL=${SB_WATCHDOG_INTERVAL:-2}
SB_WATCHDOG_CLEANUP_INTERVAL=${SB_WATCHDOG_CLEANUP_INTERVAL:-3}
SB_CORE_LOG_CHECK_TICKS=${SB_CORE_LOG_CHECK_TICKS:-30}
SB_CORE_LOG_MAX_BYTES=${SB_CORE_LOG_MAX_BYTES:-1048576}
SB_CORE_LOG_KEEP_BYTES=${SB_CORE_LOG_KEEP_BYTES:-524288}

SB_PID_FILE=${SB_PID_FILE:-${SB_RUNTIME}/sing-box.pid}
SB_WATCHDOG_PID_FILE=${SB_WATCHDOG_PID_FILE:-${SB_RUNTIME}/watchdog.pid}
SB_NET_OWNER_FILE=${SB_NET_OWNER_FILE:-${SB_RUNTIME}/net.owner}
SB_RULE_OWNER_FILE=${SB_RULE_OWNER_FILE:-${SB_RUNTIME}/rule.owner}
SB_ROUTE_OWNER_FILE=${SB_ROUTE_OWNER_FILE:-${SB_RUNTIME}/route.owner}
SB_UDP_STATE_FILE=${SB_UDP_STATE_FILE:-${SB_RUNTIME}/udp.active}
SB_CN_OWNER_FILE=${SB_CN_OWNER_FILE:-${SB_RUNTIME}/cnset.owner}
SB_LOCK_DIR=${SB_LOCK_DIR:-${SB_RUNTIME}/control.lock}

SB_IPTABLES=${SB_IPTABLES:-}
SB_IP=${SB_IP:-}
SB_NVRAM=${SB_NVRAM:-}
SB_UNAME=${SB_UNAME:-}
SB_DBUS=${SB_DBUS:-}
SB_MODPROBE=${SB_MODPROBE:-}
SB_INSMOD=${SB_INSMOD:-}
SB_LSMOD=${SB_LSMOD:-}
SB_READLINK=${SB_READLINK:-}
SB_IPSET=${SB_IPSET:-}
SB_TAIL=${SB_TAIL:-}
SB_WC=${SB_WC:-}
SB_CAT=${SB_CAT:-}
SB_TR=${SB_TR:-}
SB_IPTABLES_TARGETS_FILE=${SB_IPTABLES_TARGETS_FILE:-/proc/net/ip_tables_targets}
SB_IPTABLES_MATCHES_FILE=${SB_IPTABLES_MATCHES_FILE:-/proc/net/ip_tables_matches}
SB_MOUNTS_FILE=${SB_MOUNTS_FILE:-/proc/mounts}

SB_LAN_IFNAME=${SB_LAN_IFNAME:-}
SB_ROUTER_IPV4=${SB_ROUTER_IPV4:-}
SB_EXPECTED_EXE=${SB_EXPECTED_EXE:-}

SB_LOCK_HELD=0
SB_START_COMMITTED=0
SB_CORE_STARTED_HERE=0
SB_UDP_ACTIVE=0
SB_CN_ACTIVE=0

pick_exec() {
    for sb_pick_path in "$@"
    do
        if [ -x "${sb_pick_path}" ]; then
            printf '%s\n' "${sb_pick_path}"
            return 0
        fi
    done
    return 1
}

[ -n "${SB_IPTABLES}" ] || SB_IPTABLES=$(pick_exec /usr/sbin/iptables /sbin/iptables /usr/bin/iptables /bin/iptables 2>/dev/null)
[ -n "${SB_IP}" ] || SB_IP=$(pick_exec /usr/sbin/ip /sbin/ip /usr/bin/ip /bin/ip 2>/dev/null)
[ -n "${SB_NVRAM}" ] || SB_NVRAM=$(pick_exec /usr/sbin/nvram /sbin/nvram /usr/bin/nvram /bin/nvram 2>/dev/null)
[ -n "${SB_UNAME}" ] || SB_UNAME=$(pick_exec /usr/bin/uname /bin/uname /usr/sbin/uname /sbin/uname 2>/dev/null)
[ -n "${SB_DBUS}" ] || SB_DBUS=$(pick_exec /koolshare/bin/dbus /usr/sbin/dbus /sbin/dbus /usr/bin/dbus /bin/dbus 2>/dev/null)
[ -n "${SB_MODPROBE}" ] || SB_MODPROBE=$(pick_exec /sbin/modprobe /usr/sbin/modprobe /bin/modprobe /usr/bin/modprobe 2>/dev/null)
[ -n "${SB_INSMOD}" ] || SB_INSMOD=$(pick_exec /sbin/insmod /usr/sbin/insmod /bin/insmod /usr/bin/insmod 2>/dev/null)
[ -n "${SB_LSMOD}" ] || SB_LSMOD=$(pick_exec /sbin/lsmod /usr/sbin/lsmod /bin/lsmod /usr/bin/lsmod 2>/dev/null)
[ -n "${SB_READLINK}" ] || SB_READLINK=$(pick_exec /usr/bin/readlink /bin/readlink /usr/sbin/readlink /sbin/readlink 2>/dev/null)
[ -n "${SB_IPSET}" ] || SB_IPSET=$(pick_exec /usr/sbin/ipset /sbin/ipset /usr/bin/ipset /bin/ipset 2>/dev/null)
[ -n "${SB_TAIL}" ] || SB_TAIL=$(pick_exec /usr/bin/tail /bin/tail 2>/dev/null)
[ -n "${SB_WC}" ] || SB_WC=$(pick_exec /usr/bin/wc /bin/wc 2>/dev/null)
[ -n "${SB_CAT}" ] || SB_CAT=$(pick_exec /usr/bin/cat /bin/cat 2>/dev/null)
[ -n "${SB_TR}" ] || SB_TR=$(pick_exec /usr/bin/tr /bin/tr 2>/dev/null)

case "$0" in
    /*) SB_SELF=$0 ;;
    *) SB_SELF=$(pwd)/$0 ;;
esac

safe_prepare_log_file() {
    sb_safe_log_path=$1
    [ ! -L "${sb_safe_log_path}" ] || return 1
    if [ -e "${sb_safe_log_path}" ]; then
        [ -f "${sb_safe_log_path}" ] || return 1
    else
        (umask 077; : > "${sb_safe_log_path}") || return 1
    fi
    [ ! -L "${sb_safe_log_path}" ] && [ -f "${sb_safe_log_path}" ] || return 1
    chmod 600 "${sb_safe_log_path}" 2>/dev/null || return 1
}

log() {
    safe_prepare_log_file "${SB_LOG}" || return 1
    printf '%s [singbox] %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" "$*" >> "${SB_LOG}" 2>/dev/null
}

say() {
    printf '%s\n' "$*"
    log "$*"
}

is_uint() {
    case "$1" in
        ''|*[!0-9]*) return 1 ;;
        *) return 0 ;;
    esac
}

valid_port() {
    is_uint "$1" || return 1
    [ "$1" -ge 1 ] 2>/dev/null && [ "$1" -le 65535 ] 2>/dev/null
}

valid_ifname() {
    case "$1" in
        ''|*[!A-Za-z0-9_.:-]*) return 1 ;;
        *) return 0 ;;
    esac
}

valid_chain_name() {
    case "$1" in
        ''|*[!A-Za-z0-9_-]*) return 1 ;;
    esac
    [ "${#1}" -le 28 ]
}

valid_ipv4() {
    sb_ipv4_input=$1
    case "${sb_ipv4_input}" in
        ''|*[!0-9.]*) return 1 ;;
    esac
    sb_ipv4_old_ifs=$IFS
    IFS=.
    set -- ${sb_ipv4_input}
    IFS=$sb_ipv4_old_ifs
    [ "$#" -eq 4 ] || return 1
    for sb_ipv4_octet in "$@"
    do
        is_uint "${sb_ipv4_octet}" || return 1
        [ "${sb_ipv4_octet}" -le 255 ] 2>/dev/null || return 1
    done
    return 0
}

read_first_line() {
    [ -r "$1" ] || return 1
    IFS= read -r sb_first_line < "$1" || [ -n "${sb_first_line}" ]
    printf '%s\n' "${sb_first_line}"
}

read_pid() {
    sb_read_pid=$(read_first_line "$1" 2>/dev/null) || return 1
    is_uint "${sb_read_pid}" || return 1
    [ "${sb_read_pid}" -gt 1 ] 2>/dev/null || return 1
    printf '%s\n' "${sb_read_pid}"
}

ensure_expected_exe() {
    [ -n "${SB_EXPECTED_EXE}" ] && return 0
    [ -x "${SB_READLINK}" ] || return 1
    sb_expected_path=$("${SB_READLINK}" -f "${SB_BIN}" 2>/dev/null) || return 1
    SB_EXPECTED_EXE=${sb_expected_path}
    [ -n "${SB_EXPECTED_EXE}" ]
}

ensure_runtime() {
    mkdir -p "${SB_RUNTIME}" || return 1
    [ -d "${SB_RUNTIME}" ] || return 1
    safe_prepare_log_file "${SB_LOG}" || return 1
}

acquire_lock() {
    ensure_runtime || return 1
    if mkdir "${SB_LOCK_DIR}" 2>/dev/null; then
        printf '%s\n' "$$" > "${SB_LOCK_DIR}/pid" || {
            rm -f "${SB_LOCK_DIR}/pid" 2>/dev/null
            rmdir "${SB_LOCK_DIR}" 2>/dev/null
            return 1
        }
        SB_LOCK_HELD=1
        return 0
    fi

    sb_lock_pid=$(read_pid "${SB_LOCK_DIR}/pid" 2>/dev/null)
    if [ -z "${sb_lock_pid}" ]; then
        # Another controller may have created the directory but not completed
        # its PID write. Re-read after the bounded initialization window.
        sleep 1
        sb_lock_pid=$(read_pid "${SB_LOCK_DIR}/pid" 2>/dev/null)
    fi
    if [ -n "${sb_lock_pid}" ] && kill -0 "${sb_lock_pid}" 2>/dev/null; then
        say "已有生命周期操作正在执行（PID ${sb_lock_pid}）。"
        return 1
    fi

    rm -f "${SB_LOCK_DIR}/pid" 2>/dev/null
    rmdir "${SB_LOCK_DIR}" 2>/dev/null || return 1
    mkdir "${SB_LOCK_DIR}" 2>/dev/null || return 1
    printf '%s\n' "$$" > "${SB_LOCK_DIR}/pid" || {
        rm -f "${SB_LOCK_DIR}/pid" 2>/dev/null
        rmdir "${SB_LOCK_DIR}" 2>/dev/null
        return 1
    }
    SB_LOCK_HELD=1
    return 0
}

release_lock() {
    [ "${SB_LOCK_HELD}" = 1 ] || return 0
    sb_lock_owner=$(read_pid "${SB_LOCK_DIR}/pid" 2>/dev/null)
    if [ "${sb_lock_owner}" = "$$" ]; then
        rm -f "${SB_LOCK_DIR}/pid" 2>/dev/null
        rmdir "${SB_LOCK_DIR}" 2>/dev/null
    fi
    SB_LOCK_HELD=0
}

enabled_value() {
    if [ -n "${SB_ENABLE+x}" ]; then
        printf '%s\n' "${SB_ENABLE}"
        return 0
    fi
    [ -x "${SB_DBUS}" ] || {
        printf '0\n'
        return 0
    }
    "${SB_DBUS}" get singbox_enable 2>/dev/null
}

is_enabled() {
    [ "$(enabled_value)" = 1 ]
}

dbus_value() {
    [ -x "${SB_DBUS}" ] || return 1
    "${SB_DBUS}" get "$1" 2>/dev/null
}

udp_requested() {
    if [ -n "${SBX_UDP_OVERRIDE+x}" ]; then
        [ "${SBX_UDP_OVERRIDE}" = 1 ]
        return
    fi
    sb_effective_udp=$(dbus_value singbox_applied_udp_enable)
    [ -n "${sb_effective_udp}" ] || sb_effective_udp=$(dbus_value singbox_udp_enable)
    [ "${sb_effective_udp}" = 1 ]
}

china_direct_requested() {
    [ "$(effective_mode_value)" = china_direct ]
}

direct_mode_requested() {
    [ "$(effective_mode_value)" = direct ]
}

effective_mode_value() {
    if [ -n "${SBX_MODE_OVERRIDE+x}" ]; then
        sb_effective_mode=${SBX_MODE_OVERRIDE}
    else
        sb_effective_mode=$(dbus_value singbox_applied_mode)
        [ -n "${sb_effective_mode}" ] || sb_effective_mode=$(dbus_value singbox_mode)
    fi
    case "${sb_effective_mode}" in
        china_direct|global|direct) printf '%s\n' "${sb_effective_mode}" ;;
        *) printf '%s\n' china_direct ;;
    esac
}

recovery_required() {
    case "$(dbus_value singbox_runtime_status)" in
        rollback-error|interrupt-error|upgrade-error-attached) return 0 ;;
        *) return 1 ;;
    esac
}

transaction_override_present() {
    [ -n "${SBX_MODE_OVERRIDE+x}" ] || [ -n "${SBX_UDP_OVERRIDE+x}" ]
}

other_proxy_enabled() {
    for sb_proxy_key in ss_basic_enable merlinclash_enable koolproxy_enable
    do
        if [ "$(dbus_value "${sb_proxy_key}")" = 1 ]; then
            say "检测到其他透明代理插件已启用（${sb_proxy_key}），拒绝并发接管。"
            return 0
        fi
    done
    return 1
}

resolve_lan_values() {
    if [ -z "${SB_LAN_IFNAME}" ] && [ -x "${SB_NVRAM}" ]; then
        SB_LAN_IFNAME=$("${SB_NVRAM}" get lan_ifname 2>/dev/null)
    fi
    valid_ifname "${SB_LAN_IFNAME}" || {
        say "无法取得安全的 lan_ifname，拒绝修改防火墙。"
        return 1
    }

    if [ -z "${SB_ROUTER_IPV4}" ] && [ -x "${SB_NVRAM}" ]; then
        SB_ROUTER_IPV4=$("${SB_NVRAM}" get lan_ipaddr 2>/dev/null)
    fi
    if [ -n "${SB_ROUTER_IPV4}" ] && ! valid_ipv4 "${SB_ROUTER_IPV4}"; then
        say "lan_ipaddr 不是合法 IPv4 地址，拒绝修改防火墙。"
        return 1
    fi
    return 0
}

verify_tested_target() {
    [ -x "${SB_NVRAM}" ] || {
        say "找不到 nvram，无法复核已验证的路由器目标。"
        return 1
    }
    [ -x "${SB_UNAME}" ] || {
        say "找不到 uname，无法复核已验证的运行环境。"
        return 1
    }

    sb_target_model=$("${SB_NVRAM}" get productid 2>/dev/null)
    sb_target_firmver=$("${SB_NVRAM}" get firmver 2>/dev/null)
    sb_target_buildno=$("${SB_NVRAM}" get buildno 2>/dev/null)
    sb_target_extendno=$("${SB_NVRAM}" get extendno 2>/dev/null)
    sb_target_arch=$("${SB_UNAME}" -m 2>/dev/null)
    sb_target_kernel=$("${SB_UNAME}" -r 2>/dev/null)

    if [ "${sb_target_model}" != RT-AX86U_PRO ] || \
       [ "${sb_target_arch}" != aarch64 ] || \
       [ "${sb_target_firmver}" != 3.0.0.6 ] || \
       [ "${sb_target_buildno}" != 102.7 ] || \
       [ "${sb_target_extendno}" != 2 ] || \
       [ "${sb_target_kernel}" != 4.19.183 ]; then
        say "当前机型、固件或内核不在已验证目标内；保持直连，拒绝挂载代理规则。"
        return 1
    fi
    return 0
}

preflight() {
    ensure_runtime || {
        say "无法创建运行目录 ${SB_RUNTIME}。"
        return 1
    }
    verify_tested_target || return 1
    safe_prepare_log_file "${SB_CORE_LOG}" || {
        say "核心日志路径不是安全的普通文件，保持直连。"
        return 1
    }
    [ -x "${SB_BIN}" ] || {
        say "sing-box 核心不存在或不可执行：${SB_BIN}"
        return 1
    }
    [ -r "${SB_CONFIG}" ] || {
        say "配置文件不存在或不可读：${SB_CONFIG}"
        return 1
    }
    [ -x "${SB_IPTABLES}" ] || {
        say "找不到 iptables。"
        return 1
    }
    [ -x "${SB_IP}" ] || {
        say "找不到 ip。"
        return 1
    }
    [ -x "${SB_READLINK}" ] || {
        say "找不到 readlink，无法安全核验 PID。"
        return 1
    }
    [ -x "${SB_TR}" ] || {
        say "找不到 tr，无法安全核验监护进程。"
        return 1
    }
    ensure_expected_exe || return 1
    if sb_untracked_pid=$(find_untracked_core_pid 2>/dev/null); then
        say "发现未受 PID 文件跟踪的 sing-box 进程（PID ${sb_untracked_pid}），拒绝重复启动或接管。"
        return 1
    fi
    valid_port "${SB_TCP_PORT}" || return 1
    valid_port "${SB_UDP_PORT}" || return 1
    valid_chain_name "${SB_NAT_CHAIN}" || return 1
    valid_chain_name "${SB_MANGLE_CHAIN}" || return 1
    if [ "${SB_MARK}" != 0x40000000 ] || [ "${SB_MARK_MASK}" != 0x40000000 ]; then
        say "本版本只允许经冲突审计的 fwmark 0x40000000/0x40000000。"
        return 1
    fi
    is_uint "${SB_ROUTE_TABLE}" || return 1
    is_uint "${SB_RULE_PRIORITY}" || return 1
    resolve_lan_values || return 1
    other_proxy_enabled && return 1
    return 0
}

module_loaded() {
    [ -x "${SB_LSMOD}" ] || return 1
    "${SB_LSMOD}" 2>/dev/null | grep "^$1 " >/dev/null 2>&1
}

find_module_file() {
    sb_module_name=$1
    sb_kernel_release=$(uname -r 2>/dev/null)
    [ -n "${sb_kernel_release}" ] || return 1
    find "/lib/modules/${sb_kernel_release}" -type f -name "${sb_module_name}.ko" 2>/dev/null | sed -n '1p'
}

load_one_module() {
    sb_module_name=$1
    module_loaded "${sb_module_name}" && return 0

    if [ -x "${SB_MODPROBE}" ]; then
        "${SB_MODPROBE}" "${sb_module_name}" >/dev/null 2>&1 || \
            "${SB_MODPROBE}" "${sb_module_name}.ko" >/dev/null 2>&1
    elif [ -x "${SB_INSMOD}" ]; then
        sb_module_path=$(find_module_file "${sb_module_name}")
        [ -n "${sb_module_path}" ] && "${SB_INSMOD}" "${sb_module_path}" >/dev/null 2>&1
    else
        return 1
    fi

    module_loaded "${sb_module_name}"
}

load_modules() {
    SB_UDP_ACTIVE=0
    rm -f "${SB_UDP_STATE_FILE}" 2>/dev/null
    if ! udp_requested; then
        say "UDP 透明代理未启用；UDP 保持原路径直连。"
        return 0
    fi
    if ! grep '^TPROXY$' "${SB_IPTABLES_TARGETS_FILE}" >/dev/null 2>&1; then
        load_one_module xt_TPROXY >/dev/null 2>&1 || true
    fi
    if ! grep '^TPROXY$' "${SB_IPTABLES_TARGETS_FILE}" >/dev/null 2>&1; then
        say "内核未注册 TPROXY target；降级为仅 TCP 代理，UDP 保持直连。"
        return 0
    fi
    if ! grep '^socket$' "${SB_IPTABLES_MATCHES_FILE}" >/dev/null 2>&1; then
        load_one_module xt_socket >/dev/null 2>&1 || true
    fi
    if ! grep '^socket$' "${SB_IPTABLES_MATCHES_FILE}" >/dev/null 2>&1; then
        say "xt_socket 未注册；当前规则不依赖 socket match，继续使用 UDP TPROXY。"
    fi
    : > "${SB_UDP_STATE_FILE}" || return 1
    SB_UDP_ACTIVE=1
    return 0
}

pid_is_core() {
    sb_core_pid=$1
    is_uint "${sb_core_pid}" || return 1
    kill -0 "${sb_core_pid}" 2>/dev/null || return 1
    ensure_expected_exe || return 1
    sb_core_exe=$("${SB_READLINK}" "/proc/${sb_core_pid}/exe" 2>/dev/null) || return 1
    sb_core_exe=${sb_core_exe% (deleted)}
    [ "${sb_core_exe}" = "${SB_EXPECTED_EXE}" ] && return 0

    # MSYS is used only by the local test harness and reports an .exe suffix.
    # The router never takes this branch, but keeping it here makes the same
    # safety comparison testable without weakening the production path.
    [ "${sb_core_exe%.exe}" = "${SB_EXPECTED_EXE%.exe}" ]
}

find_untracked_core_pid() {
    ensure_expected_exe || return 1
    sb_tracked_pid=$(read_pid "${SB_PID_FILE}" 2>/dev/null)
    for sb_proc_dir in /proc/[0-9]*
    do
        [ -d "${sb_proc_dir}" ] || continue
        sb_scan_pid=${sb_proc_dir##*/}
        [ "${sb_scan_pid}" = "${sb_tracked_pid}" ] && continue
        sb_scan_exe=$("${SB_READLINK}" "${sb_proc_dir}/exe" 2>/dev/null) || continue
        sb_scan_exe=${sb_scan_exe% (deleted)}
        if [ "${sb_scan_exe}" = "${SB_EXPECTED_EXE}" ] || \
           [ "${sb_scan_exe%.exe}" = "${SB_EXPECTED_EXE%.exe}" ]; then
            printf '%s\n' "${sb_scan_pid}"
            return 0
        fi
    done
    return 1
}

find_managed_cmdline_pid() {
    [ -x "${SB_TR}" ] || return 1
    for sb_cmd_proc_dir in /proc/[0-9]*
    do
        [ -r "${sb_cmd_proc_dir}/cmdline" ] || continue
        sb_cmd_arg1=$("${SB_TR}" '\000' '\n' < "${sb_cmd_proc_dir}/cmdline" 2>/dev/null | sed -n '1p')
        [ "${sb_cmd_arg1}" = "${SB_BIN}" ] || continue
        sb_cmd_arg2=$("${SB_TR}" '\000' '\n' < "${sb_cmd_proc_dir}/cmdline" 2>/dev/null | sed -n '2p')
        sb_cmd_arg3=$("${SB_TR}" '\000' '\n' < "${sb_cmd_proc_dir}/cmdline" 2>/dev/null | sed -n '3p')
        sb_cmd_arg4=$("${SB_TR}" '\000' '\n' < "${sb_cmd_proc_dir}/cmdline" 2>/dev/null | sed -n '4p')
        if [ "${sb_cmd_arg2}" = run ] && [ "${sb_cmd_arg3}" = -c ] && \
           [ "${sb_cmd_arg4}" = "${SB_CONFIG}" ]; then
            printf '%s\n' "${sb_cmd_proc_dir##*/}"
            return 0
        fi
    done
    return 1
}

current_core_pid() {
    sb_current_pid=$(read_pid "${SB_PID_FILE}" 2>/dev/null) || return 1
    pid_is_core "${sb_current_pid}" || return 1
    printf '%s\n' "${sb_current_pid}"
}

check_config() {
    say "检查 sing-box 配置。"
    # Parser diagnostics can echo sensitive node fields. The WebUI only needs
    # the generic failure state emitted by the controller.
    "${SB_BIN}" check -c "${SB_CONFIG}" >/dev/null 2>&1
}

start_core() {
    if sb_existing_core_pid=$(current_core_pid 2>/dev/null); then
        say "sing-box 已运行（PID ${sb_existing_core_pid}）。"
        return 0
    fi

    rm -f "${SB_PID_FILE}" 2>/dev/null
    say "启动 sing-box 核心。"
    "${SB_BIN}" run -c "${SB_CONFIG}" >> "${SB_LOG}" 2>&1 &
    sb_new_core_pid=$!
    printf '%s\n' "${sb_new_core_pid}" > "${SB_PID_FILE}" || {
        kill "${sb_new_core_pid}" 2>/dev/null
        return 1
    }
    SB_CORE_STARTED_HERE=1

    sb_core_waited=0
    while [ "${sb_core_waited}" -lt "${SB_CORE_START_WAIT}" ]
    do
        sleep 1
        pid_is_core "${sb_new_core_pid}" || {
            say "sing-box 在防火墙接管流量前退出。"
            rm -f "${SB_PID_FILE}" 2>/dev/null
            return 1
        }
        sb_core_waited=$((sb_core_waited + 1))
    done
    return 0
}

stop_core() {
    sb_stop_pid=$(read_pid "${SB_PID_FILE}" 2>/dev/null)
    if [ -z "${sb_stop_pid}" ]; then
        rm -f "${SB_PID_FILE}" 2>/dev/null
        return 0
    fi
    if ! pid_is_core "${sb_stop_pid}"; then
        say "PID 文件对应的进程不是 sing-box；不发送信号。"
        rm -f "${SB_PID_FILE}" 2>/dev/null
        return 0
    fi

    say "停止 sing-box 核心（PID ${sb_stop_pid}）。"
    kill "${sb_stop_pid}" 2>/dev/null
    sb_stop_waited=0
    while [ "${sb_stop_waited}" -lt "${SB_CORE_STOP_WAIT}" ]
    do
        kill -0 "${sb_stop_pid}" 2>/dev/null || break
        sleep 1
        sb_stop_waited=$((sb_stop_waited + 1))
    done
    if kill -0 "${sb_stop_pid}" 2>/dev/null && pid_is_core "${sb_stop_pid}"; then
        kill -9 "${sb_stop_pid}" 2>/dev/null
        sb_kill_waited=0
        while [ "${sb_kill_waited}" -lt 3 ]
        do
            pid_is_core "${sb_stop_pid}" || break
            sleep 1
            sb_kill_waited=$((sb_kill_waited + 1))
        done
    fi
    if pid_is_core "${sb_stop_pid}"; then
        say "sing-box 核心未能停止；保留 PID 文件，拒绝升级或卸载。"
        return 1
    fi
    rm -f "${SB_PID_FILE}" 2>/dev/null
    return 0
}

ipt_retry() {
    sb_ipt_try=0
    while [ "${sb_ipt_try}" -lt 3 ]
    do
        "${SB_IPTABLES}" "$@" && return 0
        sb_ipt_try=$((sb_ipt_try + 1))
        [ "${sb_ipt_try}" -lt 3 ] && sleep 1
    done
    return 1
}

chain_probe() {
    sb_chain_probe_try=0
    sb_chain_probe_rc=2
    while [ "${sb_chain_probe_try}" -lt 3 ]
    do
        "${SB_IPTABLES}" -t "$1" -nL "$2" >/dev/null 2>&1
        sb_chain_probe_rc=$?
        case "${sb_chain_probe_rc}" in
            0|1) return "${sb_chain_probe_rc}" ;;
        esac
        sb_chain_probe_try=$((sb_chain_probe_try + 1))
        [ "${sb_chain_probe_try}" -lt 3 ] && sleep 1
    done
    return "${sb_chain_probe_rc}"
}

chain_exists() {
    chain_probe "$1" "$2"
}

policy_conflict() {
    sb_policy_rules=$("${SB_IP}" rule show 2>/dev/null) || return 2
    if printf '%s\n' "${sb_policy_rules}" | grep -E "^${SB_RULE_PRIORITY}:|lookup ${SB_ROUTE_TABLE}([[:space:]]|$)|table ${SB_ROUTE_TABLE}([[:space:]]|$)|fwmark (${SB_MARK}|1073741824)" >/dev/null 2>&1; then
        return 0
    fi
    sb_policy_routes=$("${SB_IP}" route show table "${SB_ROUTE_TABLE}" 2>/dev/null) || return 2
    [ -n "${sb_policy_routes}" ]
}

mark_conflict() {
    sb_mangle_rules=$("${SB_IPTABLES}" -t mangle -S 2>/dev/null) || return 2
    printf '%s\n' "${sb_mangle_rules}" | grep -E "0x40000000|1073741824" >/dev/null 2>&1
}

net_conflict_check() {
    chain_probe nat "${SB_NAT_CHAIN}"
    sb_nat_probe=$?
    chain_probe mangle "${SB_MANGLE_CHAIN}"
    sb_mangle_probe=$?
    if [ "${sb_nat_probe}" -gt 1 ] || [ "${sb_mangle_probe}" -gt 1 ]; then
        say "无法可靠检查专用防火墙链，拒绝接管。"
        return 1
    fi
    if [ "${sb_nat_probe}" = 0 ] || [ "${sb_mangle_probe}" = 0 ]; then
        say "发现同名防火墙链但没有本次运行的所有权标记，拒绝接管。"
        return 1
    fi
    if [ "${SB_UDP_ACTIVE}" = 1 ]; then
        policy_conflict
        sb_policy_probe=$?
        case "${sb_policy_probe}" in
            0) say "策略路由表、优先级或 fwmark 已被占用，拒绝接管。"; return 1 ;;
            1) ;;
            *) say "无法可靠检查策略路由冲突，拒绝接管。"; return 1 ;;
        esac
        mark_conflict
        sb_mark_probe=$?
        case "${sb_mark_probe}" in
            0) say "现有 mangle 规则已使用 ${SB_MARK}，拒绝接管。"; return 1 ;;
            1) ;;
            *) say "无法可靠检查 mangle 标记冲突，拒绝接管。"; return 1 ;;
        esac
    fi
    return 0
}

cn_set_probe() {
    [ -x "${SB_IPSET}" ] || return 2
    sb_cn_sets=$("${SB_IPSET}" list -n 2>/dev/null) || return 2
    printf '%s\n' "${sb_cn_sets}" | grep "^${SB_CN_SET}$" >/dev/null 2>&1
}

cn_set_exists() {
    cn_set_probe
}

prepare_cn_set() {
    SB_CN_ACTIVE=0
    china_direct_requested || return 0
    if [ -f "${SB_CN_OWNER_FILE}" ]; then
        cn_set_probe
        sb_cn_probe=$?
        case "${sb_cn_probe}" in
            0)
                SB_CN_ACTIVE=1
                say "复用上次未能销毁的自有大陆 IPv4 集合。"
                return 0
                ;;
            1) rm -f "${SB_CN_OWNER_FILE}" 2>/dev/null ;;
            *) say "无法核验自有大陆 IPv4 集合，保留所有权并跳过快速直连。"; return 0 ;;
        esac
    fi
    if [ ! -x "${SB_IPSET}" ] || [ ! -r "${SB_CN_CIDRS_FILE}" ]; then
        say "未找到 ipset 或大陆 IPv4 清单；继续运行，但大陆直连流量将经过 sing-box 判断。"
        return 0
    fi
    cn_set_probe
    sb_cn_probe=$?
    case "${sb_cn_probe}" in
        0) say "发现无所有权的 ${SB_CN_SET} ipset，跳过快速大陆直连以避免误改。"; return 0 ;;
        1) ;;
        *) say "无法核验 ipset 状态；跳过快速大陆直连。"; return 0 ;;
    esac

    sb_cn_restore="${SB_RUNTIME}/cnset.restore"
    {
        printf 'create %s hash:net family inet hashsize 8192 maxelem 65536\n' "${SB_CN_SET}"
        while IFS= read -r sb_cn_cidr || [ -n "${sb_cn_cidr}" ]
        do
            case "${sb_cn_cidr}" in
                ''|'#'*) continue ;;
                *[!0-9./]*) continue ;;
            esac
            printf 'add %s %s\n' "${SB_CN_SET}" "${sb_cn_cidr}"
        done < "${SB_CN_CIDRS_FILE}"
    } > "${sb_cn_restore}" || return 0

    # Record ownership before the mutating command. If ipset restore partially
    # succeeds, a failed rollback still leaves enough state for the next stop.
    : > "${SB_CN_OWNER_FILE}" || {
        rm -f "${sb_cn_restore}" 2>/dev/null
        return 0
    }
    if "${SB_IPSET}" restore < "${sb_cn_restore}" >/dev/null 2>&1; then
        SB_CN_ACTIVE=1
        say "已加载大陆 IPv4 快速直连集合。"
    else
        "${SB_IPSET}" destroy "${SB_CN_SET}" >/dev/null 2>&1
        cn_set_probe
        [ "$?" = 1 ] && rm -f "${SB_CN_OWNER_FILE}" 2>/dev/null
        say "大陆 IPv4 ipset 加载失败；继续使用 sing-box 内部规则判断。"
    fi
    rm -f "${sb_cn_restore}" 2>/dev/null
    return 0
}

append_cn_bypass() {
    sb_cn_table=$1
    sb_cn_chain=$2
    sb_cn_proto=$3
    [ "${SB_CN_ACTIVE}" = 1 ] || return 0
    cn_set_exists || return 0
    ipt_retry -t "${sb_cn_table}" -A "${sb_cn_chain}" -p "${sb_cn_proto}" -m set --match-set "${SB_CN_SET}" dst -j RETURN
}

append_direct_cidrs() {
    sb_direct_table=$1
    sb_direct_chain=$2
    sb_direct_proto=$3
    for sb_direct_cidr in \
        0.0.0.0/8 \
        10.0.0.0/8 \
        100.64.0.0/10 \
        127.0.0.0/8 \
        169.254.0.0/16 \
        172.16.0.0/12 \
        192.0.0.0/24 \
        192.0.2.0/24 \
        192.88.99.0/24 \
        192.168.0.0/16 \
        198.18.0.0/15 \
        198.51.100.0/24 \
        203.0.113.0/24 \
        224.0.0.0/4 \
        240.0.0.0/4
    do
        ipt_retry -t "${sb_direct_table}" -A "${sb_direct_chain}" -p "${sb_direct_proto}" -d "${sb_direct_cidr}" -j RETURN || return 1
    done

    if [ -n "${SB_ROUTER_IPV4}" ]; then
        ipt_retry -t "${sb_direct_table}" -A "${sb_direct_chain}" -p "${sb_direct_proto}" -d "${SB_ROUTER_IPV4}/32" -j RETURN || return 1
    fi
    return 0
}

append_node_exclusions() {
    sb_node_table=$1
    sb_node_chain=$2
    sb_node_proto=$3
    [ -r "${SB_NODE_IPS_FILE}" ] || return 0

    while IFS= read -r sb_node_ip || [ -n "${sb_node_ip}" ]
    do
        case "${sb_node_ip}" in
            ''|'#'*) continue ;;
        esac
        if ! valid_ipv4 "${sb_node_ip}"; then
            say "节点直连清单包含非法 IPv4：${sb_node_ip}"
            return 1
        fi
        ipt_retry -t "${sb_node_table}" -A "${sb_node_chain}" -p "${sb_node_proto}" -d "${sb_node_ip}/32" -j RETURN || return 1
    done < "${SB_NODE_IPS_FILE}"
    return 0
}

create_tcp_chain() {
    ipt_retry -t nat -N "${SB_NAT_CHAIN}" || return 1
    # Return before firmware DNAT: LAN clients reaching a router-owned WAN/LAN
    # address (including hairpin port-forwards) must continue through the
    # original ASUSWRT PREROUTING rules instead of being redirected locally.
    ipt_retry -t nat -A "${SB_NAT_CHAIN}" -p tcp -m addrtype --dst-type LOCAL -j RETURN || return 1
    # Keep all LAN DNS (including public resolvers such as 8.8.8.8) on the
    # firmware's original path. This plugin does not take ownership of DNS.
    ipt_retry -t nat -A "${SB_NAT_CHAIN}" -p tcp --dport 53 -j RETURN || return 1
    append_direct_cidrs nat "${SB_NAT_CHAIN}" tcp || return 1
    append_node_exclusions nat "${SB_NAT_CHAIN}" tcp || return 1
    append_cn_bypass nat "${SB_NAT_CHAIN}" tcp || return 1
    ipt_retry -t nat -A "${SB_NAT_CHAIN}" -p tcp -j REDIRECT --to-ports "${SB_TCP_PORT}"
}

create_udp_chain() {
    ipt_retry -t mangle -N "${SB_MANGLE_CHAIN}" || return 1
    ipt_retry -t mangle -A "${SB_MANGLE_CHAIN}" -p udp -m addrtype --dst-type LOCAL -j RETURN || return 1
    ipt_retry -t mangle -A "${SB_MANGLE_CHAIN}" -p udp --dport 53 -j RETURN || return 1
    ipt_retry -t mangle -A "${SB_MANGLE_CHAIN}" -p udp -m mark --mark "${SB_MARK}/${SB_MARK_MASK}" -j RETURN || return 1
    append_direct_cidrs mangle "${SB_MANGLE_CHAIN}" udp || return 1
    append_node_exclusions mangle "${SB_MANGLE_CHAIN}" udp || return 1
    append_cn_bypass mangle "${SB_MANGLE_CHAIN}" udp || return 1
    ipt_retry -t mangle -A "${SB_MANGLE_CHAIN}" -p udp -j TPROXY --on-port "${SB_UDP_PORT}" --tproxy-mark "${SB_MARK}/${SB_MARK_MASK}"
}

add_policy_route() {
    # Claim the audited empty slots before mutation. This avoids an unowned
    # route/rule if a command succeeds but a later marker write fails.
    : > "${SB_ROUTE_OWNER_FILE}" || return 1
    if ! "${SB_IP}" route add local 0.0.0.0/0 dev lo table "${SB_ROUTE_TABLE}"; then
        rm -f "${SB_ROUTE_OWNER_FILE}" 2>/dev/null
        return 1
    fi
    : > "${SB_RULE_OWNER_FILE}" || return 1
    "${SB_IP}" rule add fwmark "${SB_MARK}/${SB_MARK_MASK}" table "${SB_ROUTE_TABLE}" priority "${SB_RULE_PRIORITY}" || return 1
    return 0
}

net_up() {
    resolve_lan_values || return 1

    if [ -f "${SB_NET_OWNER_FILE}" ] || [ -f "${SB_RULE_OWNER_FILE}" ] || [ -f "${SB_ROUTE_OWNER_FILE}" ] || [ -f "${SB_CN_OWNER_FILE}" ]; then
        net_down || return 1
    fi
    net_conflict_check || return 1
    prepare_cn_set

    printf '%s\n' "${SB_LAN_IFNAME}" > "${SB_NET_OWNER_FILE}" || return 1
    create_tcp_chain || {
        net_down
        return 1
    }
    if [ "${SB_UDP_ACTIVE}" = 1 ]; then
        create_udp_chain || {
            net_down
            return 1
        }
        add_policy_route || {
            net_down
            return 1
        }
    fi

    # Attach only after both chains and the TPROXY route are complete.
    ipt_retry -t nat -I PREROUTING 1 -i "${SB_LAN_IFNAME}" -p tcp -j "${SB_NAT_CHAIN}" || {
        net_down
        return 1
    }
    if [ "${SB_UDP_ACTIVE}" = 1 ]; then
        ipt_retry -t mangle -I PREROUTING 1 -i "${SB_LAN_IFNAME}" -p udp -j "${SB_MANGLE_CHAIN}" || {
            net_down
            return 1
        }
    fi

    if [ "${SB_UDP_ACTIVE}" = 1 ]; then
        say "IPv4 TCP REDIRECT 与 UDP TPROXY 已接管 ${SB_LAN_IFNAME}。"
    else
        say "IPv4 TCP REDIRECT 已接管 ${SB_LAN_IFNAME}；UDP 保持直连。"
    fi
    return 0
}

delete_tcp_jump() {
    sb_delete_if=$1
    chain_probe nat "${SB_NAT_CHAIN}"
    sb_delete_chain_rc=$?
    case "${sb_delete_chain_rc}" in
        0) ;;
        1) return 0 ;;
        *) return 1 ;;
    esac
    sb_delete_count=0
    while [ "${sb_delete_count}" -lt 8 ]
    do
        "${SB_IPTABLES}" -t nat -C PREROUTING -i "${sb_delete_if}" -p tcp -j "${SB_NAT_CHAIN}" >/dev/null 2>&1
        sb_check_rc=$?
        case "${sb_check_rc}" in
            0)
                ipt_retry -t nat -D PREROUTING -i "${sb_delete_if}" -p tcp -j "${SB_NAT_CHAIN}" >/dev/null 2>&1 || return 1
                ;;
            1) return 0 ;;
            *) sleep 1 ;;
        esac
        sb_delete_count=$((sb_delete_count + 1))
    done
    return 1
}

delete_udp_jump() {
    sb_delete_if=$1
    chain_probe mangle "${SB_MANGLE_CHAIN}"
    sb_delete_chain_rc=$?
    case "${sb_delete_chain_rc}" in
        0) ;;
        1) return 0 ;;
        *) return 1 ;;
    esac
    sb_delete_count=0
    while [ "${sb_delete_count}" -lt 8 ]
    do
        "${SB_IPTABLES}" -t mangle -C PREROUTING -i "${sb_delete_if}" -p udp -j "${SB_MANGLE_CHAIN}" >/dev/null 2>&1
        sb_check_rc=$?
        case "${sb_check_rc}" in
            0)
                ipt_retry -t mangle -D PREROUTING -i "${sb_delete_if}" -p udp -j "${SB_MANGLE_CHAIN}" >/dev/null 2>&1 || return 1
                ;;
            1) return 0 ;;
            *) sleep 1 ;;
        esac
        sb_delete_count=$((sb_delete_count + 1))
    done
    return 1
}

delete_policy_rule() {
    [ -f "${SB_RULE_OWNER_FILE}" ] || return 0
    sb_all_rules=$("${SB_IP}" rule show 2>/dev/null) || return 1
    sb_owned_rule=$(printf '%s\n' "${sb_all_rules}" | grep -E "^${SB_RULE_PRIORITY}:.*fwmark ${SB_MARK}(/${SB_MARK_MASK})?.*(lookup|table) ${SB_ROUTE_TABLE}([[:space:]]|$)")
    if [ -n "${sb_owned_rule}" ]; then
        "${SB_IP}" rule del fwmark "${SB_MARK}/${SB_MARK_MASK}" table "${SB_ROUTE_TABLE}" priority "${SB_RULE_PRIORITY}" >/dev/null 2>&1 || return 1
    fi
    sb_all_rules=$("${SB_IP}" rule show 2>/dev/null) || return 1
    sb_owned_rule=$(printf '%s\n' "${sb_all_rules}" | grep -E "^${SB_RULE_PRIORITY}:.*fwmark ${SB_MARK}(/${SB_MARK_MASK})?.*(lookup|table) ${SB_ROUTE_TABLE}([[:space:]]|$)")
    [ -z "${sb_owned_rule}" ] || return 1
    rm -f "${SB_RULE_OWNER_FILE}" 2>/dev/null
    return 0
}

delete_policy_route() {
    [ -f "${SB_ROUTE_OWNER_FILE}" ] || return 0
    sb_owned_route=$("${SB_IP}" route show table "${SB_ROUTE_TABLE}" 2>/dev/null) || return 1
    if [ -n "${sb_owned_route}" ]; then
        "${SB_IP}" route del local 0.0.0.0/0 dev lo table "${SB_ROUTE_TABLE}" >/dev/null 2>&1 || return 1
    fi
    sb_owned_route=$("${SB_IP}" route show table "${SB_ROUTE_TABLE}" 2>/dev/null) || return 1
    [ -z "${sb_owned_route}" ] || return 1
    rm -f "${SB_ROUTE_OWNER_FILE}" 2>/dev/null
    return 0
}

net_down() {
    sb_owned_if=$(read_first_line "${SB_NET_OWNER_FILE}" 2>/dev/null)
    sb_nat_chain_present=0
    sb_mangle_chain_present=0
    chain_probe nat "${SB_NAT_CHAIN}"
    sb_nat_probe=$?
    chain_probe mangle "${SB_MANGLE_CHAIN}"
    sb_mangle_probe=$?
    case "${sb_nat_probe}" in
        0) sb_nat_chain_present=1 ;;
        1) ;;
        *) say "无法确认 TCP 专用链状态；拒绝停止核心。"; return 1 ;;
    esac
    case "${sb_mangle_probe}" in
        0) sb_mangle_chain_present=1 ;;
        1) ;;
        *) say "无法确认 UDP 专用链状态；拒绝停止核心。"; return 1 ;;
    esac

    if [ "${sb_nat_chain_present}" = 1 ] || [ "${sb_mangle_chain_present}" = 1 ]; then
        if [ ! -f "${SB_NET_OWNER_FILE}" ]; then
            say "同名专用链存在但所有权标记缺失；拒绝猜测性清理或停止核心。"
            return 1
        fi
        if ! valid_ifname "${sb_owned_if}"; then
            say "网络所有权标记中的 LAN 接口无效；拒绝停止核心。"
            return 1
        fi
    fi

    if valid_ifname "${sb_owned_if}"; then
        # Fail open first: detach PREROUTING before touching the core or route.
        delete_tcp_jump "${sb_owned_if}" || {
            say "无法确认 TCP PREROUTING 已摘除；为避免断网，不允许停止核心。"
            return 1
        }
        delete_udp_jump "${sb_owned_if}" || {
            say "无法确认 UDP PREROUTING 已摘除；为避免断网，不允许停止核心。"
            return 1
        }
    fi

    sb_chains_safe=1
    if [ -f "${SB_NET_OWNER_FILE}" ]; then
        chain_probe nat "${SB_NAT_CHAIN}"
        sb_nat_probe=$?
        case "${sb_nat_probe}" in
            0)
                if ipt_retry -t nat -F "${SB_NAT_CHAIN}" >/dev/null 2>&1; then
                    ipt_retry -t nat -X "${SB_NAT_CHAIN}" >/dev/null 2>&1 || true
                else
                    sb_chains_safe=0
                fi
                ;;
            1) ;;
            *) sb_chains_safe=0 ;;
        esac
        chain_probe mangle "${SB_MANGLE_CHAIN}"
        sb_mangle_probe=$?
        case "${sb_mangle_probe}" in
            0)
                if ipt_retry -t mangle -F "${SB_MANGLE_CHAIN}" >/dev/null 2>&1; then
                    ipt_retry -t mangle -X "${SB_MANGLE_CHAIN}" >/dev/null 2>&1 || true
                else
                    sb_chains_safe=0
                fi
                ;;
            1) ;;
            *) sb_chains_safe=0 ;;
        esac
    fi

    if [ "${sb_chains_safe}" != 1 ]; then
        say "专用链无法清空；为避免流量黑洞，不允许停止核心。"
        return 1
    fi

    delete_policy_rule || say "专用策略规则暂未清除，已保留所有权标记供下次重试。"
    delete_policy_route || say "专用路由暂未清除，已保留所有权标记供下次重试。"
    chain_probe nat "${SB_NAT_CHAIN}"
    sb_nat_probe=$?
    chain_probe mangle "${SB_MANGLE_CHAIN}"
    sb_mangle_probe=$?
    if [ "${sb_nat_probe}" = 1 ] && [ "${sb_mangle_probe}" = 1 ]; then
        rm -f "${SB_NET_OWNER_FILE}" 2>/dev/null
    else
        say "专用空链尚未确认清除，但已与 PREROUTING 脱离。"
    fi

    if [ -f "${SB_CN_OWNER_FILE}" ]; then
        cn_set_probe
        sb_cn_probe=$?
        case "${sb_cn_probe}" in
            0)
                if "${SB_IPSET}" destroy "${SB_CN_SET}" >/dev/null 2>&1; then
                    rm -f "${SB_CN_OWNER_FILE}" 2>/dev/null
                else
                    say "大陆直连 ipset 暂未清除，已保留所有权标记供下次重试。"
                fi
                ;;
            1) rm -f "${SB_CN_OWNER_FILE}" 2>/dev/null ;;
            *) say "无法核验大陆直连 ipset，已保留所有权标记供下次重试。" ;;
        esac
    fi
    return 0
}

watchdog_is_ours() {
    sb_watchdog_check_pid=$1
    is_uint "${sb_watchdog_check_pid}" || return 1
    kill -0 "${sb_watchdog_check_pid}" 2>/dev/null || return 1
    [ -r "/proc/${sb_watchdog_check_pid}/cmdline" ] || return 1
    [ -x "${SB_TR}" ] || return 1
    sb_watchdog_arg2=$("${SB_TR}" '\000' '\n' < "/proc/${sb_watchdog_check_pid}/cmdline" 2>/dev/null | sed -n '2p')
    sb_watchdog_arg3=$("${SB_TR}" '\000' '\n' < "/proc/${sb_watchdog_check_pid}/cmdline" 2>/dev/null | sed -n '3p')
    [ "${sb_watchdog_arg2}" = "${SB_SELF}" ] && [ "${sb_watchdog_arg3}" = watchdog ]
}

start_watchdog() {
    sb_watch_core_pid=$1
    stop_watchdog
    /bin/sh "${SB_SELF}" watchdog "${sb_watch_core_pid}" >> "${SB_LOG}" 2>&1 &
    sb_new_watchdog_pid=$!
    printf '%s\n' "${sb_new_watchdog_pid}" > "${SB_WATCHDOG_PID_FILE}" || {
        kill "${sb_new_watchdog_pid}" 2>/dev/null
        return 1
    }
    sleep 1
    kill -0 "${sb_new_watchdog_pid}" 2>/dev/null
}

stop_watchdog() {
    sb_stop_watchdog_pid=$(read_pid "${SB_WATCHDOG_PID_FILE}" 2>/dev/null)
    if [ -n "${sb_stop_watchdog_pid}" ] && [ "${sb_stop_watchdog_pid}" != "$$" ] && watchdog_is_ours "${sb_stop_watchdog_pid}"; then
        kill "${sb_stop_watchdog_pid}" 2>/dev/null
    fi
    rm -f "${SB_WATCHDOG_PID_FILE}" 2>/dev/null
}

rotate_core_log_if_needed() {
    [ -f "${SB_CORE_LOG}" ] || return 0
    [ ! -L "${SB_CORE_LOG}" ] || return 0
    [ -x "${SB_TAIL}" ] && [ -x "${SB_WC}" ] && [ -x "${SB_CAT}" ] || return 0
    is_uint "${SB_CORE_LOG_MAX_BYTES}" || return 0
    is_uint "${SB_CORE_LOG_KEEP_BYTES}" || return 0
    sb_core_log_size=$("${SB_WC}" -c < "${SB_CORE_LOG}" 2>/dev/null) || return 0
    is_uint "${sb_core_log_size}" || return 0
    [ "${sb_core_log_size}" -gt "${SB_CORE_LOG_MAX_BYTES}" ] 2>/dev/null || return 0

    sb_core_log_tmp="${SB_CORE_LOG}.rotate.$$"
    rm -f "${sb_core_log_tmp}" 2>/dev/null
    "${SB_TAIL}" -c "${SB_CORE_LOG_KEEP_BYTES}" "${SB_CORE_LOG}" > "${sb_core_log_tmp}" 2>/dev/null || {
        rm -f "${sb_core_log_tmp}" 2>/dev/null
        return 0
    }
    # sing-box keeps this inode open with O_APPEND. Truncate/rewrite in place
    # instead of rename; a few racing log lines may be reordered, never network
    # state. Every failure is deliberately non-fatal to the lifecycle.
    : > "${SB_CORE_LOG}" 2>/dev/null || {
        rm -f "${sb_core_log_tmp}" 2>/dev/null
        return 0
    }
    "${SB_CAT}" "${sb_core_log_tmp}" >> "${SB_CORE_LOG}" 2>/dev/null || true
    rm -f "${sb_core_log_tmp}" 2>/dev/null
    log "核心日志超过限制，已在原文件内保留最近约 ${SB_CORE_LOG_KEEP_BYTES} 字节。"
    return 0
}

watchdog_exit_guard() {
    release_lock
    sb_watchdog_owner=$(read_pid "${SB_WATCHDOG_PID_FILE}" 2>/dev/null)
    if [ "${sb_watchdog_owner}" = "$$" ]; then
        rm -f "${SB_WATCHDOG_PID_FILE}" 2>/dev/null
    fi
}

watchdog_main() {
    sb_watched_core_pid=$1
    is_uint "${sb_watched_core_pid}" || return 2
    ensure_runtime || return 2
    if ! is_uint "${SB_CORE_LOG_CHECK_TICKS}" || [ "${SB_CORE_LOG_CHECK_TICKS}" -lt 1 ] 2>/dev/null; then
        SB_CORE_LOG_CHECK_TICKS=30
    fi
    trap 'watchdog_exit_guard' 0
    trap 'exit 0' 1 2 15
    sb_core_log_ticks=0
    while pid_is_core "${sb_watched_core_pid}"
    do
        sleep "${SB_WATCHDOG_INTERVAL}"
        sb_core_log_ticks=$((sb_core_log_ticks + 1))
        if [ "${sb_core_log_ticks}" -ge "${SB_CORE_LOG_CHECK_TICKS}" ] 2>/dev/null; then
            rotate_core_log_if_needed
            sb_core_log_ticks=0
        fi
    done

    sb_recorded_core_pid=$(read_pid "${SB_PID_FILE}" 2>/dev/null)
    if [ "${sb_recorded_core_pid}" = "${sb_watched_core_pid}" ]; then
        say "监护发现 sing-box 异常退出，立即撤销透明代理规则。"
        # The listener is already gone, so a one-shot detach attempt is not
        # enough: transient xtables contention would otherwise leave a traffic
        # black hole. Serialize with manual lifecycle actions and retry until
        # the owned PREROUTING jumps are confirmed absent.
        while ! acquire_lock
        do
            sleep "${SB_WATCHDOG_CLEANUP_INTERVAL}"
        done
        while ! net_down
        do
            say "紧急摘除尚未成功；保留所有权并继续重试。"
            sleep "${SB_WATCHDOG_CLEANUP_INTERVAL}"
        done
        say "异常退出后的透明代理规则已撤销，网络恢复直连。"
        rm -f "${SB_PID_FILE}" 2>/dev/null
        rm -f "${SB_UDP_STATE_FILE}" 2>/dev/null
        if [ -x "${SB_DBUS}" ]; then
            "${SB_DBUS}" set singbox_runtime_status=crashed-direct >/dev/null 2>&1 || true
            "${SB_DBUS}" set "singbox_last_error=核心异常退出且已恢复直连" >/dev/null 2>&1 || true
        fi
        release_lock
    fi
    return 0
}

start_exit_guard() {
    if [ "${SB_START_COMMITTED}" != 1 ]; then
        if net_down; then
            stop_watchdog
            if [ "${SB_CORE_STARTED_HERE}" = 1 ]; then
                stop_core
            fi
        else
            say "规则未能安全摘除；暂留核心运行以避免流量黑洞。"
        fi
    fi
    release_lock
}

enter_direct_bypass_locked() {
    # A direct profile is a real bypass state, not a direct outbound behind
    # still-attached interception rules.
    if ! net_down; then
        say "直连旁路无法确认摘除规则；核心和监护保持运行，等待重试。"
        return 1
    fi
    say "透明代理规则已撤销，网络恢复原生直连。"
    stop_watchdog
    stop_core || {
        say "规则已摘除，但核心未能停止；保持直连并保留 PID 供重试。"
        return 1
    }
    rm -f "${SB_UDP_STATE_FILE}" 2>/dev/null
    say "直连模式已进入完全旁路：核心关闭，PREROUTING 未接管。"
    return 0
}

controller_start() {
    acquire_lock || return 1
    SB_START_COMMITTED=0
    SB_CORE_STARTED_HERE=0
    trap 'start_exit_guard' 0
    trap 'exit 1' 1 2 15

    if ! is_enabled; then
        say "插件处于关闭状态，不启动核心或网络规则。"
        SB_START_COMMITTED=1
        trap - 0 1 2 15
        release_lock
        return 0
    fi

    if recovery_required && ! transaction_override_present; then
        # The previous transaction could not prove whether the old or new
        # in-memory config survived. Never rebuild interception around that
        # ambiguity; a WebUI apply supplies explicit overrides and may retry.
        net_down || say "恢复等待状态下仍无法确认摘除规则；核心保持运行。"
        say "检测到未完成的配置事务；保持直连，等待用户重新应用设置。"
        return 1
    fi

    if direct_mode_requested; then
        enter_direct_bypass_locked || return 1
        SB_START_COMMITTED=1
        trap - 0 1 2 15
        release_lock
        return 0
    fi

    preflight || return 1
    check_config || {
        say "配置校验失败，保持直连。"
        return 1
    }
    load_modules || return 1
    start_core || return 1
    sb_started_core_pid=$(current_core_pid 2>/dev/null) || return 1
    start_watchdog "${sb_started_core_pid}" || {
        say "监护进程启动失败，已恢复直连。"
        return 1
    }
    pid_is_core "${sb_started_core_pid}" || {
        say "核心在规则接管前退出，保持直连。"
        return 1
    }

    # Core and its fail-open monitor first, network rules last.
    net_up || {
        say "透明代理规则应用失败，已恢复直连。"
        return 1
    }
    pid_is_core "${sb_started_core_pid}" || {
        say "核心在规则接管过程中退出，立即恢复直连。"
        net_down || say "立即摘除失败，监护进程将持续重试。"
        return 1
    }

    SB_START_COMMITTED=1
    trap - 0 1 2 15
    release_lock
    say "sing-box 启动完成。"
    return 0
}

controller_stop() {
    acquire_lock || return 1
    trap 'release_lock' 0
    trap 'exit 1' 1 2 15

    # Required order: direct traffic first, then watchdog, then core.
    if ! net_down; then
        say "规则未能安全摘除；核心和监护保持运行。"
        return 1
    fi
    say "透明代理规则已撤销，网络恢复直连。"
    stop_watchdog
    stop_core || {
        say "核心未能停止；保持网络直连并保留进程状态供重试。"
        return 1
    }
    rm -f "${SB_UDP_STATE_FILE}" 2>/dev/null

    trap - 0 1 2 15
    release_lock
    say "sing-box 已停止。"
    return 0
}

controller_reload_net() {
    acquire_lock || return 1
    trap 'release_lock' 0
    trap 'exit 1' 1 2 15

    if ! is_enabled; then
        net_down || {
            say "插件已关闭，但残留规则未能安全摘除。"
            return 1
        }
        say "插件已关闭；仅执行了残留规则清理。"
        trap - 0 1 2 15
        release_lock
        return 0
    fi
    if recovery_required && ! transaction_override_present; then
        net_down || {
            say "恢复等待状态下规则仍无法安全摘除。"
            return 1
        }
        say "未完成的配置事务阻止自动重挂规则；网络保持直连。"
        return 1
    fi
    if direct_mode_requested; then
        enter_direct_bypass_locked || return 1
        trap - 0 1 2 15
        release_lock
        return 0
    fi
    preflight || return 1
    sb_reload_pid=$(current_core_pid 2>/dev/null) || {
        if net_down; then
            say "核心未运行；保持直连，不重建规则。"
        else
            say "核心未运行且规则紧急清理失败；保留状态供下次重试。"
        fi
        return 1
    }
    load_modules || {
        net_down || say "模块加载失败，且现有规则未能安全摘除。"
        return 1
    }
    net_down || {
        say "现有规则未能安全摘除；保持核心运行并终止重建。"
        return 1
    }
    pid_is_core "${sb_reload_pid}" || {
        say "核心在规则重建前退出；保持直连。"
        return 1
    }
    start_watchdog "${sb_reload_pid}" || {
        say "无法恢复监护进程；保持直连，不重新接管。"
        return 1
    }
    net_up || {
        if net_down; then
            say "防火墙事件后的规则恢复失败；保持直连。"
        else
            say "规则恢复及回滚均失败；保留核心运行并等待重试。"
        fi
        return 1
    }
    pid_is_core "${sb_reload_pid}" || {
        say "核心在规则重建过程中退出，立即恢复直连。"
        net_down || say "立即摘除失败，监护进程将持续重试。"
        return 1
    }

    trap - 0 1 2 15
    release_lock
    say "透明代理规则已安全重建。"
    return 0
}

mount_source_for() {
    sb_mount_path=$1
    [ "${sb_mount_path}" = / ] || sb_mount_path=${sb_mount_path%/}
    awk -v sb_path="${sb_mount_path}" '$2 == sb_path { print $1; exit }' "${SB_MOUNTS_FILE}" 2>/dev/null
}

unmount_affects_install() {
    sb_unmount_arg=$1
    [ -n "${sb_unmount_arg}" ] || return 1
    [ "${sb_unmount_arg}" = / ] || sb_unmount_arg=${sb_unmount_arg%/}

    sb_unmount_root=$("${SB_READLINK}" -f "${SB_ROOT}" 2>/dev/null)
    sb_unmount_path=$("${SB_READLINK}" -f "${sb_unmount_arg}" 2>/dev/null)
    if [ -n "${sb_unmount_root}" ] && [ -n "${sb_unmount_path}" ]; then
        case "${sb_unmount_root}" in
            "${sb_unmount_path}"|"${sb_unmount_path}"/*) return 0 ;;
        esac
    fi

    sb_jffs_source=$(mount_source_for /jffs)
    [ -n "${sb_jffs_source}" ] || return 1
    [ "${sb_unmount_arg}" = "${sb_jffs_source}" ] && return 0
    sb_event_source=$(mount_source_for "${sb_unmount_arg}")
    [ -n "${sb_event_source}" ] && [ "${sb_event_source}" = "${sb_jffs_source}" ]
}

controller_unmount() {
    if ! unmount_affects_install "${1:-}"; then
        say "卸载事件不影响 /jffs，忽略：${1:-未提供路径}"
        return 0
    fi
    say "检测到承载 /jffs 的存储即将卸载，先同步恢复直连。"
    controller_stop
}

controller_mount() {
    if ! unmount_affects_install "${1:-}"; then
        say "挂载事件不影响 /jffs，忽略：${1:-未提供路径}"
        return 0
    fi
    if current_core_pid >/dev/null 2>&1; then
        controller_reload_net
    else
        controller_start
    fi
}

controller_verify_clean() {
    sb_clean=1
    [ -x "${SB_IPTABLES}" ] || {
        say "无法核验清理状态：iptables 不可用。"
        return 1
    }
    [ -x "${SB_IP}" ] || {
        say "无法核验清理状态：ip 不可用。"
        return 1
    }

    if sb_clean_pid=$(current_core_pid 2>/dev/null); then
        say "清理核验失败：sing-box 核心仍在运行（PID ${sb_clean_pid}）。"
        sb_clean=0
    fi
    if sb_clean_pid=$(find_untracked_core_pid 2>/dev/null); then
        say "清理核验失败：发现未跟踪的 sing-box 核心（PID ${sb_clean_pid}）。"
        sb_clean=0
    fi
    if sb_clean_pid=$(find_managed_cmdline_pid 2>/dev/null); then
        say "清理核验失败：插件命令行对应的 sing-box 核心仍在运行（PID ${sb_clean_pid}）。"
        sb_clean=0
    fi
    chain_probe nat "${SB_NAT_CHAIN}"
    sb_clean_nat=$?
    chain_probe mangle "${SB_MANGLE_CHAIN}"
    sb_clean_mangle=$?
    if [ "${sb_clean_nat}" = 0 ] || [ "${sb_clean_mangle}" = 0 ]; then
        say "清理核验失败：专用防火墙链仍存在。"
        sb_clean=0
    elif [ "${sb_clean_nat}" -gt 1 ] || [ "${sb_clean_mangle}" -gt 1 ]; then
        say "清理核验失败：无法可靠读取专用防火墙链状态。"
        sb_clean=0
    fi
    for sb_clean_file in \
        "${SB_NET_OWNER_FILE}" \
        "${SB_RULE_OWNER_FILE}" \
        "${SB_ROUTE_OWNER_FILE}" \
        "${SB_CN_OWNER_FILE}"
    do
        if [ -e "${sb_clean_file}" ]; then
            say "清理核验失败：所有权状态仍存在（${sb_clean_file##*/}）。"
            sb_clean=0
        fi
    done
    sb_clean_watchdog=$(read_pid "${SB_WATCHDOG_PID_FILE}" 2>/dev/null)
    if [ -n "${sb_clean_watchdog}" ] && watchdog_is_ours "${sb_clean_watchdog}"; then
        say "清理核验失败：监护进程仍在运行。"
        sb_clean=0
    fi
    [ "${sb_clean}" = 1 ]
}

controller_status() {
    ensure_runtime >/dev/null 2>&1
    sb_status_enabled=$(enabled_value)
    sb_status_mode=$(effective_mode_value)
    if sb_status_core_pid=$(current_core_pid 2>/dev/null); then
        sb_status_core="running:${sb_status_core_pid}"
    else
        sb_status_core=stopped
    fi
    sb_status_if=$(read_first_line "${SB_NET_OWNER_FILE}" 2>/dev/null)
    if valid_ifname "${sb_status_if}" && \
       "${SB_IPTABLES}" -t nat -C PREROUTING -i "${sb_status_if}" -p tcp -j "${SB_NAT_CHAIN}" >/dev/null 2>&1; then
        if "${SB_IPTABLES}" -t mangle -C PREROUTING -i "${sb_status_if}" -p udp -j "${SB_MANGLE_CHAIN}" >/dev/null 2>&1; then
            sb_status_net="attached-tcp-udp:${sb_status_if}"
        else
            sb_status_net="attached-tcp-only:${sb_status_if}"
        fi
    else
        sb_status_net=direct
    fi
    sb_status_runtime=$(dbus_value singbox_runtime_status)
    case "${sb_status_runtime}" in
        rollback-error|interrupt-error|upgrade-error-attached) sb_status_health=recovery-required ;;
        *) sb_status_health= ;;
    esac
    if [ -n "${sb_status_health}" ]; then
        :
    elif [ "${sb_status_enabled}" = 1 ] && [ "${sb_status_mode}" = direct ] && \
       [ "${sb_status_core}" = stopped ] && [ "${sb_status_net}" = direct ]; then
        sb_status_health=direct-bypass
    elif [ "${sb_status_enabled}" = 1 ] && \
         [ "${sb_status_runtime}" = crashed-direct ] && \
         [ "${sb_status_core}" = stopped ] && [ "${sb_status_net}" = direct ]; then
        sb_status_health=fail-open
    else
        sb_status_health=normal
    fi
    printf 'enabled=%s\nmode=%s\ncore=%s\nnetwork=%s\nhealth=%s\n' \
        "${sb_status_enabled}" "${sb_status_mode}" "${sb_status_core}" "${sb_status_net}" "${sb_status_health}"
}

usage() {
    printf 'Usage: %s {start|stop|restart|reload-net|unmount PATH|verify-clean|status|watchdog PID}\n' "$0"
}

case "${1:-}" in
    start)
        controller_start
        ;;
    stop)
        controller_stop
        ;;
    restart)
        controller_stop && controller_start
        ;;
    wan-start)
        if current_core_pid >/dev/null 2>&1; then
            controller_reload_net
        else
            controller_start
        fi
        ;;
    mount)
        controller_mount "${2:-}"
        ;;
    nat-start|reload-net)
        controller_reload_net
        ;;
    unmount)
        controller_unmount "${2:-}"
        ;;
    verify-clean)
        controller_verify_clean
        ;;
    status)
        controller_status
        ;;
    watchdog)
        watchdog_main "${2:-}"
        ;;
    *)
        usage
        exit 2
        ;;
esac
