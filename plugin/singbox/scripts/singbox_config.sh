#!/bin/sh

. /koolshare/scripts/singbox_base.sh

REQUEST_ID=$1
ACTION=$2
ACTION_LOCK="${SB_RUNTIME}/action.lock"
APPLY_TRANSACTION_ACTIVE=0
APPLY_HAD_CONFIG=0
APPLY_BACKUP=
APPLY_CANDIDATE=
APPLY_SETTING_MODE=china_direct
APPLY_SETTING_SELECTED=auto
APPLY_SETTING_UDP=0
APPLY_SETTING_LOG_LEVEL=warn
APPLY_PREVIOUS_MODE=china_direct
APPLY_PREVIOUS_SELECTED=auto
APPLY_PREVIOUS_UDP=0
APPLY_PREVIOUS_LOG_LEVEL=warn
APPLY_WAS_RUNNING=0

restore_previous_settings() {
    sb_commit_applied_settings "${APPLY_PREVIOUS_MODE}" "${APPLY_PREVIOUS_SELECTED}" \
        "${APPLY_PREVIOUS_UDP}" "${APPLY_PREVIOUS_LOG_LEVEL}"
}

sb_ensure_dirs || exit 1
[ -n "${REQUEST_ID}" ] && http_response "${REQUEST_ID}"

if ! sb_lock_acquire "${ACTION_LOCK}"; then
    sb_log "另一项管理操作仍在执行，请稍后重试。"
    sb_finish_marker
    exit 1
fi

cleanup_action() {
    sb_lock_release "${ACTION_LOCK}"
}

interrupt_action() {
    trap - 1 2 15
    if [ "${APPLY_TRANSACTION_ACTIVE}" = 1 ]; then
        # A signal can arrive after config.json was replaced but before the
        # lifecycle reports a successful switch. Stop first so restoring the
        # old file can never leave new in-memory state paired with old disk.
        if "${SB_SERVICE}" stop interrupted-apply >> "${SB_LOG_FILE}" 2>&1; then
            APPLY_RESTORE_OK=1
            if [ "${APPLY_HAD_CONFIG}" = 1 ] && [ -f "${APPLY_BACKUP}" ]; then
                sb_atomic_copy "${APPLY_BACKUP}" "${SB_CONFIG_FILE}" 600 || APPLY_RESTORE_OK=0
            else
                rm -f "${SB_CONFIG_FILE}" 2>/dev/null || APPLY_RESTORE_OK=0
            fi
            dbus set singbox_enable=0
            if [ "${APPLY_RESTORE_OK}" = 1 ]; then
                restore_previous_settings >/dev/null 2>&1 || true
                dbus set singbox_runtime_status="interrupted"
                dbus set singbox_last_error="应用被中断，旧配置已恢复，当前保持直连"
            else
                dbus set singbox_runtime_status="rollback-error"
                dbus set singbox_last_error="应用被中断且旧配置恢复失败，当前保持直连"
                APPLY_BACKUP=
            fi
        else
            # Detach ambiguity deliberately keeps the core alive. Do not put
            # an old file under a possibly new running process.
            sb_commit_applied_settings "${APPLY_SETTING_MODE}" "${APPLY_SETTING_SELECTED}" \
                "${APPLY_SETTING_UDP}" "${APPLY_SETTING_LOG_LEVEL}" >/dev/null 2>&1 || true
            dbus set singbox_runtime_status="interrupt-error"
            dbus set singbox_last_error="应用被中断且未能安全停止核心；保留当前文件和核心供重试"
            APPLY_BACKUP=
        fi
    fi
    rm -f "${APPLY_CANDIDATE}" "${APPLY_BACKUP}" 2>/dev/null
    cleanup_action
    trap - 0
    exit 1
}
trap 'cleanup_action' 0
trap 'interrupt_action' 1 2 15

# Koolshare persists submitted fields before invoking this backend. Keep the
# requested values separate from the last settings that actually reached the
# core/rules, so a failed apply can restore both disk and DBus truthfully.
sb_snapshot_public_settings
APPLY_SETTING_MODE=${SB_SNAPSHOT_MODE}
APPLY_SETTING_SELECTED=${SB_SNAPSHOT_SELECTED}
APPLY_SETTING_UDP=${SB_SNAPSHOT_UDP}
APPLY_SETTING_LOG_LEVEL=${SB_SNAPSHOT_LOG_LEVEL}
sb_snapshot_applied_settings
APPLY_PREVIOUS_MODE=${SB_SNAPSHOT_MODE}
APPLY_PREVIOUS_SELECTED=${SB_SNAPSHOT_SELECTED}
APPLY_PREVIOUS_UDP=${SB_SNAPSHOT_UDP}
APPLY_PREVIOUS_LOG_LEVEL=${SB_SNAPSHOT_LOG_LEVEL}

service_running() {
    "${SB_SERVICE}" status 2>/dev/null | grep '^core=running:' >/dev/null 2>&1
}

apply_enabled_config() {
    if [ "${APPLY_SETTING_MODE}" = direct ]; then
        # A direct profile is a true bypass state. It must remain usable before
        # the first subscription and must not require nodes, config or core.
        if SBX_MODE_OVERRIDE="${APPLY_SETTING_MODE}" SBX_UDP_OVERRIDE="${APPLY_SETTING_UDP}" \
           "${SB_SERVICE}" start webui >> "${SB_LOG_FILE}" 2>&1; then
            if sb_commit_applied_settings "${APPLY_SETTING_MODE}" "${APPLY_SETTING_SELECTED}" \
                "${APPLY_SETTING_UDP}" "${APPLY_SETTING_LOG_LEVEL}"; then
                dbus set singbox_runtime_status="direct-bypass"
                dbus set singbox_last_error=""
                return 0
            fi
            restore_previous_settings >/dev/null 2>&1 || true
            dbus set singbox_enable=0
            dbus set singbox_runtime_status="rollback-error"
            dbus set singbox_last_error="直连旁路已进入，但生效设置记录失败"
            return 1
        fi
        restore_previous_settings >/dev/null 2>&1 || true
        dbus set singbox_runtime_status="stop-error"
        dbus set singbox_last_error="未能安全进入直连旁路，原核心暂时保留"
        return 1
    fi

    CANDIDATE="${SB_RUNTIME}/config.apply.$$"
    BACKUP="${SB_RUNTIME}/config.backup.$$"
    APPLY_CANDIDATE=${CANDIDATE}
    APPLY_BACKUP=${BACKUP}
    APPLY_HAD_CONFIG=0
    rm -f "${CANDIDATE}" "${BACKUP}" 2>/dev/null
    [ -f "${SB_CONFIG_FILE}" ] && APPLY_HAD_CONFIG=1
    if [ "${APPLY_HAD_CONFIG}" = 1 ] && ! cp -f "${SB_CONFIG_FILE}" "${BACKUP}"; then
        sb_log "无法备份当前配置；未生成或提交任何新配置。"
        dbus set singbox_runtime_status="backup-error"
        dbus set singbox_last_error="无法备份当前配置，未应用新设置"
        rm -f "${CANDIDATE}" "${BACKUP}" 2>/dev/null
        return 1
    fi

    SBX_MODE_OVERRIDE="${APPLY_SETTING_MODE}" \
    SBX_SELECTED_OVERRIDE="${APPLY_SETTING_SELECTED}" \
    SBX_UDP_OVERRIDE="${APPLY_SETTING_UDP}" \
    SBX_LOG_LEVEL_OVERRIDE="${APPLY_SETTING_LOG_LEVEL}" \
    "${SB_GENERATE}" "${SB_NODES_FILE}" "${CANDIDATE}" || {
        restore_previous_settings >/dev/null 2>&1 || true
        if service_running; then
            dbus set singbox_runtime_status="rollback"
            dbus set singbox_last_error="配置检查失败，运行中的旧配置已保留"
        else
            dbus set singbox_enable=0
            dbus set singbox_runtime_status="config-error"
            dbus set singbox_last_error="配置检查失败，当前保持直连"
        fi
        rm -f "${CANDIDATE}" "${BACKUP}" 2>/dev/null
        return 1
    }
    APPLY_TRANSACTION_ACTIVE=1
    sb_atomic_copy "${CANDIDATE}" "${SB_CONFIG_FILE}" 600 || {
        APPLY_TRANSACTION_ACTIVE=0
        restore_previous_settings >/dev/null 2>&1 || true
        sb_log "无法原子写入配置文件。"
        if service_running; then
            dbus set singbox_runtime_status="rollback"
            dbus set singbox_last_error="配置写入失败，运行中的旧配置已保留"
        else
            dbus set singbox_enable=0
            dbus set singbox_runtime_status="config-error"
            dbus set singbox_last_error="配置写入失败，当前保持直连"
        fi
        rm -f "${CANDIDATE}" "${BACKUP}" 2>/dev/null
        return 1
    }

    APPLY_WAS_RUNNING=0
    if service_running; then
        APPLY_WAS_RUNNING=1
        SERVICE_ACTION=restart
    else
        SERVICE_ACTION=start
    fi
    if SBX_MODE_OVERRIDE="${APPLY_SETTING_MODE}" SBX_UDP_OVERRIDE="${APPLY_SETTING_UDP}" \
       "${SB_SERVICE}" "${SERVICE_ACTION}" webui >> "${SB_LOG_FILE}" 2>&1; then
        if sb_commit_applied_settings "${APPLY_SETTING_MODE}" "${APPLY_SETTING_SELECTED}" \
            "${APPLY_SETTING_UDP}" "${APPLY_SETTING_LOG_LEVEL}"; then
            APPLY_TRANSACTION_ACTIVE=0
            dbus set singbox_runtime_status="running"
            dbus set singbox_last_error=""
            rm -f "${CANDIDATE}" "${BACKUP}" 2>/dev/null
            return 0
        fi
        sb_log "核心已启动，但生效设置记录失败；转入安全回滚。"
    fi

    sb_log "新设置启动失败；先确认核心和规则完全停止，再尝试恢复旧配置。"
    if ! "${SB_SERVICE}" stop rollback-apply >> "${SB_LOG_FILE}" 2>&1; then
        # The failed start/restart may still have a live core or attached jump.
        # Restoring old disk here would pair it with unknown in-memory state.
        APPLY_TRANSACTION_ACTIVE=0
        if [ "${APPLY_WAS_RUNNING}" = 1 ]; then
            # restart stops before it starts. A failed stop therefore leaves
            # the old in-memory core authoritative even though disk is new.
            restore_previous_settings >/dev/null 2>&1 || true
        else
            sb_commit_applied_settings "${APPLY_SETTING_MODE}" "${APPLY_SETTING_SELECTED}" \
                "${APPLY_SETTING_UDP}" "${APPLY_SETTING_LOG_LEVEL}" >/dev/null 2>&1 || true
        fi
        dbus set singbox_runtime_status="rollback-error"
        dbus set singbox_last_error="新设置失败且未能安全停止核心；保留新配置和现有核心供重试"
        rm -f "${CANDIDATE}" "${BACKUP}" 2>/dev/null
        return 1
    fi

    dbus set singbox_enable=0
    restore_previous_settings >/dev/null 2>&1 || true
    APPLY_RESTORE_OK=1
    if [ "${APPLY_HAD_CONFIG}" = 1 ] && [ -f "${BACKUP}" ]; then
        sb_atomic_copy "${BACKUP}" "${SB_CONFIG_FILE}" 600 || APPLY_RESTORE_OK=0
    elif [ "${APPLY_HAD_CONFIG}" = 0 ]; then
        rm -f "${SB_CONFIG_FILE}" 2>/dev/null || APPLY_RESTORE_OK=0
    else
        APPLY_RESTORE_OK=0
    fi
    if [ "${APPLY_RESTORE_OK}" != 1 ]; then
        APPLY_TRANSACTION_ACTIVE=0
        dbus set singbox_runtime_status="rollback-error"
        dbus set singbox_last_error="新设置已停止，但旧配置文件恢复失败；当前保持直连"
        rm -f "${CANDIDATE}" 2>/dev/null
        return 1
    fi

    if [ "${APPLY_HAD_CONFIG}" = 1 ]; then
        dbus set singbox_enable=1
        if "${SB_SERVICE}" start rollback-apply >> "${SB_LOG_FILE}" 2>&1; then
            APPLY_TRANSACTION_ACTIVE=0
            dbus set singbox_runtime_status="rollback"
            dbus set singbox_last_error="新设置失败，已在安全停止后恢复旧配置"
        else
            APPLY_TRANSACTION_ACTIVE=0
            if "${SB_SERVICE}" stop rollback-old-start >> "${SB_LOG_FILE}" 2>&1; then
                dbus set singbox_enable=0
                dbus set singbox_runtime_status="rollback-error"
                dbus set singbox_last_error="旧配置也未能启动，当前保持直连"
            else
                dbus set singbox_enable=1
                dbus set singbox_runtime_status="rollback-error"
                dbus set singbox_last_error="旧配置启动异常且未能安全停止；保留核心供重试"
            fi
        fi
    else
        APPLY_TRANSACTION_ACTIVE=0
        dbus set singbox_enable=0
        dbus set singbox_runtime_status="rollback-error"
        dbus set singbox_last_error="首次启动失败，已安全停止并恢复无配置直连状态"
    fi
    rm -f "${CANDIDATE}" "${BACKUP}" 2>/dev/null
    return 1
}

disable_service() {
    if "${SB_SERVICE}" stop webui >> "${SB_LOG_FILE}" 2>&1; then
        dbus set singbox_enable=0
        dbus set singbox_runtime_status="stopped"
        dbus set singbox_last_error=""
        return 0
    fi
    # If rules could not be detached, the lifecycle deliberately leaves the
    # core alive. Keep the DBus switch truthful so a later stop can retry.
    dbus set singbox_enable=1
    dbus set singbox_runtime_status="stop-error"
    dbus set singbox_last_error="未能安全摘除规则，核心暂时保留"
    return 1
}

case "${ACTION}" in
    apply|restart|start)
        sb_log "开始应用设置（订阅地址不会写入日志）。"
        if [ "$(sb_dbus_get singbox_enable)" = 1 ] || [ "${ACTION}" = start ]; then
            [ "${ACTION}" = start ] && dbus set singbox_enable=1
            apply_enabled_config || true
        else
            if disable_service; then
                # While disabled no disk rewrite is needed: the next enable or
                # subscription update generates and validates a fresh config.
                # This avoids pairing an old retained core with new disk state.
                if ! sb_commit_applied_settings "${APPLY_SETTING_MODE}" "${APPLY_SETTING_SELECTED}" \
                    "${APPLY_SETTING_UDP}" "${APPLY_SETTING_LOG_LEVEL}"; then
                    restore_previous_settings >/dev/null 2>&1 || true
                    dbus set singbox_runtime_status="settings-error"
                    dbus set singbox_last_error="服务已停止，但保存生效设置失败"
                fi
            else
                # Detach ambiguity leaves the old core authoritative.
                restore_previous_settings >/dev/null 2>&1 || true
            fi
        fi
        sb_sync_schedule
        ;;
    update-subscription)
        restore_previous_settings >/dev/null 2>&1 || true
        sb_log "开始事务式订阅更新。"
        "${SB_SUBSCRIBE}" webui || true
        sb_sync_schedule
        ;;
    stop)
        restore_previous_settings >/dev/null 2>&1 || true
        dbus set singbox_enable=0
        disable_service || true
        sb_sync_schedule
        ;;
    clear-log)
        restore_previous_settings >/dev/null 2>&1 || true
        if sb_prepare_log_file "${SB_LOG_FILE}" && sb_prepare_log_file "${SB_CORE_LOG}"; then
            : > "${SB_LOG_FILE}"
            : > "${SB_CORE_LOG}"
            chmod 600 "${SB_LOG_FILE}" "${SB_CORE_LOG}" 2>/dev/null
            sb_log "日志已清空。"
        else
            dbus set singbox_last_error="日志路径不是安全的普通文件，拒绝清空"
        fi
        ;;
    *)
        restore_previous_settings >/dev/null 2>&1 || true
        sb_log "未知管理操作已被拒绝。"
        ;;
esac

sb_finish_marker
exit 0
