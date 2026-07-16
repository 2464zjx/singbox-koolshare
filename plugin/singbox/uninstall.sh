#!/bin/sh

KSROOT="/koolshare"
RUNTIME="/tmp/singbox-runtime"
ACTION_LOCK="${RUNTIME}/action.lock"
ACTION_LOCK_HELD=0
UNINSTALL_QUIESCED=0
UNINSTALL_COMMITTED=0
UNINSTALL_WAS_ENABLED=0
CRU=
SCHEDULE_REMOVED=0
OLD_AUTO_UPDATE=0
OLD_UPDATE_HOUR=4

pick_exec() {
    for CANDIDATE in "$@"
    do
        [ -x "${CANDIDATE}" ] && printf '%s\n' "${CANDIDATE}" && return 0
    done
    return 1
}

refuse_uninstall() {
    printf '%s\n' "singbox: $1"
    if [ "${UNINSTALL_QUIESCED}" = 1 ] && [ "${UNINSTALL_COMMITTED}" != 1 ] && [ -x "${KSROOT}/bin/dbus" ]; then
        "${KSROOT}/bin/dbus" set "singbox_enable=${UNINSTALL_WAS_ENABLED}" >/dev/null 2>&1
    fi
    restore_previous_schedule
    release_action_lock
    exit 1
}

release_action_lock() {
    [ "${ACTION_LOCK_HELD}" = 1 ] || return 0
    ACTION_OWNER=$(sed -n '1p' "${ACTION_LOCK}/pid" 2>/dev/null)
    if [ "${ACTION_OWNER}" = "$$" ]; then
        rm -f "${ACTION_LOCK}/pid" 2>/dev/null
        rmdir "${ACTION_LOCK}" 2>/dev/null
    fi
    ACTION_LOCK_HELD=0
}

acquire_action_lock() {
    mkdir -p "${RUNTIME}" || return 1
    chmod 700 "${RUNTIME}" 2>/dev/null
    if mkdir "${ACTION_LOCK}" 2>/dev/null; then
        printf '%s\n' "$$" > "${ACTION_LOCK}/pid" || {
            rm -f "${ACTION_LOCK}/pid" 2>/dev/null
            rmdir "${ACTION_LOCK}" 2>/dev/null
            return 1
        }
        ACTION_LOCK_HELD=1
        return 0
    fi
    ACTION_OWNER=$(sed -n '1p' "${ACTION_LOCK}/pid" 2>/dev/null)
    case "${ACTION_OWNER}" in
        ''|*[!0-9]*)
            sleep 1
            ACTION_OWNER=$(sed -n '1p' "${ACTION_LOCK}/pid" 2>/dev/null)
            case "${ACTION_OWNER}" in ''|*[!0-9]*) ACTION_OWNER= ;; esac
            ;;
    esac
    if [ -n "${ACTION_OWNER}" ] && kill -0 "${ACTION_OWNER}" 2>/dev/null; then
        return 1
    fi
    rm -f "${ACTION_LOCK}/pid" 2>/dev/null
    rmdir "${ACTION_LOCK}" 2>/dev/null || return 1
    mkdir "${ACTION_LOCK}" 2>/dev/null || return 1
    printf '%s\n' "$$" > "${ACTION_LOCK}/pid" || {
        rm -f "${ACTION_LOCK}/pid" 2>/dev/null
        rmdir "${ACTION_LOCK}" 2>/dev/null
        return 1
    }
    ACTION_LOCK_HELD=1
}

restore_previous_schedule() {
    [ "${UNINSTALL_COMMITTED}" != 1 ] || return 0
    [ "${SCHEDULE_REMOVED}" = 1 ] || return 0
    [ "${OLD_AUTO_UPDATE}" = 1 ] || return 0
    [ -x "${CRU:-}" ] || return 0
    [ -x "${KSROOT}/scripts/singbox_subscribe.sh" ] || return 0
    case "${OLD_UPDATE_HOUR}" in
        ''|*[!0-9]*) OLD_UPDATE_HOUR=4 ;;
        *) [ "${OLD_UPDATE_HOUR}" -le 23 ] 2>/dev/null || OLD_UPDATE_HOUR=4 ;;
    esac
    "${CRU}" a singbox_update "0 ${OLD_UPDATE_HOUR} * * * ${KSROOT}/scripts/singbox_subscribe.sh cron" >/dev/null 2>&1 || true
}

interrupt_uninstall() {
    trap - 1 2 15
    refuse_uninstall "卸载过程被中断；安装文件未继续删除。"
}

if [ -f "${KSROOT}/scripts/base.sh" ]; then
    . "${KSROOT}/scripts/base.sh"
fi

printf '%s\n' "singbox: 正在先恢复直连，再卸载插件……"

acquire_action_lock || refuse_uninstall "订阅或 WebUI 操作正在执行；本次卸载安全中止，请稍后重试。"
trap 'interrupt_uninstall' 1 2 15
if [ -x "${KSROOT}/bin/dbus" ]; then
    UNINSTALL_WAS_ENABLED=$("${KSROOT}/bin/dbus" get singbox_enable 2>/dev/null)
    [ "${UNINSTALL_WAS_ENABLED}" = 1 ] || UNINSTALL_WAS_ENABLED=0
    OLD_AUTO_UPDATE=$("${KSROOT}/bin/dbus" get singbox_auto_update 2>/dev/null)
    [ "${OLD_AUTO_UPDATE}" = 1 ] || OLD_AUTO_UPDATE=0
    OLD_UPDATE_HOUR=$("${KSROOT}/bin/dbus" get singbox_update_hour 2>/dev/null)
fi
CRU=$(pick_exec /usr/sbin/cru /sbin/cru /usr/bin/cru /bin/cru 2>/dev/null)
if [ -x "${CRU:-}" ]; then
    "${CRU}" d singbox_update >/dev/null 2>&1
    SCHEDULE_REMOVED=1
fi
if [ -x "${KSROOT}/bin/dbus" ]; then
    UNINSTALL_QUIESCED=1
    "${KSROOT}/bin/dbus" set singbox_enable=0 >/dev/null 2>&1
fi

if [ -x "${KSROOT}/scripts/singbox_service.sh" ]; then
    if ! "${KSROOT}/scripts/singbox_service.sh" stop uninstall >/dev/null 2>&1; then
        refuse_uninstall "未能确认代理规则已安全摘除或核心已停止。为避免断网，本次卸载已中止。"
    fi
    if ! "${KSROOT}/scripts/singbox_service.sh" verify-clean >/dev/null 2>&1; then
        refuse_uninstall "仍检测到插件网络状态或核心进程；本次卸载已中止，请重试。"
    fi
else
    IPTABLES=$(pick_exec /usr/sbin/iptables /sbin/iptables /usr/bin/iptables /bin/iptables 2>/dev/null)
    [ -x "${IPTABLES}" ] || refuse_uninstall "清理后端缺失且无法调用 iptables；拒绝猜测性卸载。"
    if "${IPTABLES}" -t nat -nL SINGBOX_TCP >/dev/null 2>&1 || \
       "${IPTABLES}" -t mangle -nL SINGBOX_UDP >/dev/null 2>&1; then
        refuse_uninstall "发现代理链但清理后端缺失；请先恢复完整安装包后重试。"
    fi
    for OWNER in net.owner rule.owner route.owner cnset.owner sing-box.pid watchdog.pid
    do
        [ ! -e "${RUNTIME}/${OWNER}" ] || refuse_uninstall "发现残留状态 ${OWNER}，请先恢复完整安装包后重试。"
    done

    READLINK=$(pick_exec /usr/bin/readlink /bin/readlink /usr/sbin/readlink /sbin/readlink 2>/dev/null)
    [ -x "${READLINK}" ] || refuse_uninstall "无法核验残留核心进程；拒绝猜测性卸载。"
    TR=$(pick_exec /usr/bin/tr /bin/tr 2>/dev/null)
    [ -x "${TR}" ] || refuse_uninstall "无法核验残留核心命令行；拒绝猜测性卸载。"
    CORE_REAL=$("${READLINK}" -f "${KSROOT}/bin/sing-box" 2>/dev/null)
    for PROC_DIR in /proc/[0-9]*
    do
        [ -d "${PROC_DIR}" ] || continue
        if [ -n "${CORE_REAL}" ]; then
            if PROC_EXE=$("${READLINK}" "${PROC_DIR}/exe" 2>/dev/null); then
                PROC_EXE=${PROC_EXE% (deleted)}
                [ "${PROC_EXE}" != "${CORE_REAL}" ] || refuse_uninstall "发现仍在运行的 sing-box 核心，请先恢复完整安装包后重试。"
            fi
        fi

        # If the binary was already unlinked, readlink -f can no longer supply
        # a comparison path. Match the exact argv shape used by our service;
        # never kill by process name or a partial grep.
        [ -r "${PROC_DIR}/cmdline" ] || continue
        PROC_ARG1=$("${TR}" '\000' '\n' < "${PROC_DIR}/cmdline" 2>/dev/null | sed -n '1p')
        [ "${PROC_ARG1}" = "${KSROOT}/bin/sing-box" ] || continue
        PROC_ARG2=$("${TR}" '\000' '\n' < "${PROC_DIR}/cmdline" 2>/dev/null | sed -n '2p')
        PROC_ARG3=$("${TR}" '\000' '\n' < "${PROC_DIR}/cmdline" 2>/dev/null | sed -n '3p')
        PROC_ARG4=$("${TR}" '\000' '\n' < "${PROC_DIR}/cmdline" 2>/dev/null | sed -n '4p')
        if [ "${PROC_ARG2}" = run ] && [ "${PROC_ARG3}" = -c ] && \
           [ "${PROC_ARG4}" = "${KSROOT}/configs/singbox/config.json" ]; then
            refuse_uninstall "发现已删除映像但仍在运行的 sing-box 核心，请先恢复完整安装包后重试。"
        fi
    done
fi

UNINSTALL_COMMITTED=1
rm -f \
    "${KSROOT}/bin/sing-box" \
    "${KSROOT}/bin/singbox-sub" \
    "${KSROOT}/init.d/S99singbox.sh" \
    "${KSROOT}/init.d/N99singbox.sh" \
    "${KSROOT}/init.d/M99singbox.sh" \
    "${KSROOT}/init.d/U99singbox.sh" \
    "${KSROOT}/webs/Module_singbox.asp" \
    "${KSROOT}/res/icon-singbox.png" \
    "${KSROOT}/scripts/singbox_base.sh" \
    "${KSROOT}/scripts/singbox_config.sh" \
    "${KSROOT}/scripts/singbox_generate.sh" \
    "${KSROOT}/scripts/singbox_hook.sh" \
    "${KSROOT}/scripts/singbox_service.sh" \
    "${KSROOT}/scripts/singbox_status.sh" \
    "${KSROOT}/scripts/singbox_subscribe.sh" \
    "${KSROOT}/scripts/uninstall_singbox.sh"
rm -rf "${KSROOT}/singbox" \
    /tmp/upload/singbox_log.txt /tmp/upload/singbox_core.log \
    /tmp/upload/singbox_nodes.json >/dev/null 2>&1

# Keep validated nodes/configuration so reinstalling does not destroy user data.
DBUS=$(pick_exec "${KSROOT}/bin/dbus" /usr/sbin/dbus /sbin/dbus /usr/bin/dbus /bin/dbus 2>/dev/null)
if [ -x "${DBUS}" ]; then
    for KEY in $("${DBUS}" list singbox_ 2>/dev/null | cut -d '=' -f 1)
    do
        "${DBUS}" remove "${KEY}" >/dev/null 2>&1
    done
    for KEY in version install name title description
    do
        "${DBUS}" remove "softcenter_module_singbox_${KEY}" >/dev/null 2>&1
    done
    "${DBUS}" remove sbx_sub_url_1 >/dev/null 2>&1
    "${DBUS}" remove sbx_sub_url_2 >/dev/null 2>&1
fi

trap - 1 2 15
release_action_lock
rm -rf "${RUNTIME}" >/dev/null 2>&1

printf '%s\n' "singbox: 卸载完成；用户节点与配置保留在 ${KSROOT}/configs/singbox。"
exit 0
