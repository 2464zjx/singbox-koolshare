#!/bin/sh

. /koolshare/scripts/singbox_base.sh

SOURCE=${1:-manual}
ACTION_LOCK="${SB_RUNTIME}/action.lock"
LOCK_DIR="${SB_RUNTIME}/subscribe.lock"
WORK_DIR="${SB_RUNTIME}/subscribe.$$"
OWNS_ACTION_LOCK=0
OWNS_SUBSCRIBE_LOCK=0
SUB_COMMIT_PHASE=none
SUB_HAD_NODES=0
SUB_HAD_CONFIG=0
OLD_NODES="${WORK_DIR}/nodes.old"
OLD_CONFIG="${WORK_DIR}/config.old"

sb_ensure_dirs || exit 1

cleanup_subscribe() {
    rm -rf "${WORK_DIR}" 2>/dev/null
    [ "${OWNS_SUBSCRIBE_LOCK}" = 1 ] && sb_lock_release "${LOCK_DIR}"
    [ "${OWNS_ACTION_LOCK}" = 1 ] && sb_lock_release "${ACTION_LOCK}"
}

interrupt_subscribe() {
    trap - 1 2 15
    case "${SUB_COMMIT_PHASE}" in
        nodes-writing|config-writing)
            SUB_SAFE_TO_RESTORE=1
            if [ "${SUB_COMMIT_PHASE}" = config-writing ] && \
               [ "$(sb_dbus_get singbox_enable)" = 1 ]; then
                if "${SB_SERVICE}" stop interrupted-subscription >> "${SB_LOG_FILE}" 2>&1; then
                    dbus set singbox_enable=0
                else
                    SUB_SAFE_TO_RESTORE=0
                fi
            fi

            if [ "${SUB_SAFE_TO_RESTORE}" = 1 ]; then
                SUB_SIGNAL_RESTORE_OK=1
                if [ "${SUB_HAD_NODES}" = 1 ] && [ -f "${OLD_NODES}" ]; then
                    sb_atomic_copy "${OLD_NODES}" "${SB_NODES_FILE}" 600 || SUB_SIGNAL_RESTORE_OK=0
                else
                    rm -f "${SB_NODES_FILE}" 2>/dev/null || SUB_SIGNAL_RESTORE_OK=0
                fi
                if [ "${SUB_COMMIT_PHASE}" = config-writing ]; then
                    if [ "${SUB_HAD_CONFIG}" = 1 ] && [ -f "${OLD_CONFIG}" ]; then
                        sb_atomic_copy "${OLD_CONFIG}" "${SB_CONFIG_FILE}" 600 || SUB_SIGNAL_RESTORE_OK=0
                    else
                        rm -f "${SB_CONFIG_FILE}" 2>/dev/null || SUB_SIGNAL_RESTORE_OK=0
                    fi
                fi
                if [ "${SUB_SIGNAL_RESTORE_OK}" = 1 ]; then
                    dbus set singbox_sub_last_error="订阅更新被中断，旧文件已恢复"
                    dbus set singbox_last_error="订阅更新被中断，旧文件已恢复"
                    dbus set singbox_runtime_status="interrupted"
                else
                    dbus set singbox_sub_last_error="订阅更新被中断且旧文件恢复失败"
                    dbus set singbox_last_error="节点与配置可能不一致，请勿启用并检查存储"
                    dbus set singbox_runtime_status="rollback-error"
                fi
            else
                # Keep the newly committed files beside the possibly new
                # running core; restoring old disk here would create drift.
                dbus set singbox_sub_last_error="订阅更新被中断且未能安全停止核心"
                dbus set singbox_last_error="保留当前文件和核心供重试"
                dbus set singbox_runtime_status="interrupt-error"
            fi
            ;;
    esac
    cleanup_subscribe
    trap - 0
    exit 1
}
trap 'cleanup_subscribe' 0
trap 'interrupt_subscribe' 1 2 15

# WebUI calls this script while singbox_config.sh owns action.lock. Cron and
# direct SSH calls must acquire the same global lock themselves so they cannot
# replace nodes/config while Apply, Stop or Uninstall is changing lifecycle
# state. A caller claiming "webui" is trusted only when its parent owns it.
INHERITED_ACTION_LOCK=0
if [ "${SOURCE}" = webui ]; then
    ACTION_OWNER=$(sed -n '1p' "${ACTION_LOCK}/pid" 2>/dev/null)
    if [ -n "${PPID:-}" ] && [ "${ACTION_OWNER}" = "${PPID}" ] && kill -0 "${ACTION_OWNER}" 2>/dev/null; then
        INHERITED_ACTION_LOCK=1
    fi
fi
if [ "${INHERITED_ACTION_LOCK}" != 1 ]; then
    if ! sb_lock_acquire "${ACTION_LOCK}"; then
        sb_log "另一项管理操作正在执行，本次订阅更新跳过。"
        exit 1
    fi
    OWNS_ACTION_LOCK=1
fi
if ! sb_lock_acquire "${LOCK_DIR}"; then
    sb_log "已有订阅更新正在运行，本次操作跳过。"
    exit 1
fi
OWNS_SUBSCRIBE_LOCK=1

mkdir -p "${WORK_DIR}" || exit 1
chmod 700 "${WORK_DIR}" 2>/dev/null

CURL=$(sb_pick_exec "${KSROOT}/bin/curl" /usr/sbin/curl /sbin/curl /usr/bin/curl /bin/curl 2>/dev/null)
WGET=$(sb_pick_exec "${KSROOT}/bin/wget" /usr/sbin/wget /sbin/wget /usr/bin/wget /bin/wget 2>/dev/null)

valid_subscription_url() {
    [ "${#1}" -le 4096 ] || return 1
    case "$1" in
        http://*|https://*) ;;
        *) return 1 ;;
    esac
    sb_clean_url=$(printf '%s' "$1" | tr -d '\r\n')
    [ "${sb_clean_url}" = "$1" ] || return 1
    return 0
}

download_subscription() {
    sb_download_url=$1
    sb_download_output=$2
    if ! valid_subscription_url "${sb_download_url}"; then
        sb_log "订阅地址格式无效；只允许 HTTP/HTTPS，且不能包含换行。"
        return 1
    fi
    case "${sb_download_url}" in
        https://*) sb_redirect_proto='=https' ;;
        http://*) sb_redirect_proto='=http,https' ;;
    esac
    rm -f "${sb_download_output}" 2>/dev/null
    if [ -x "${CURL}" ]; then
        if ! (
            ulimit -f 4096 >/dev/null 2>&1 || true
            "${CURL}" -fsSL --proto '=http,https' --proto-redir "${sb_redirect_proto}" \
                --connect-timeout 15 --max-time 120 --max-redirs 5 --retry 2 \
                -A "singbox-koolshare/0.1.0" -o "${sb_download_output}" "${sb_download_url}"
        ) >/dev/null 2>&1; then
            rm -f "${sb_download_output}" 2>/dev/null
            return 1
        fi
    elif [ -x "${WGET}" ]; then
        case "${sb_download_url}" in
            https://*)
                sb_log "HTTPS 订阅需要 curl 才能禁止重定向降级；未使用 wget 回退。"
                return 1
                ;;
        esac
        if ! (
            ulimit -f 4096 >/dev/null 2>&1 || true
            "${WGET}" -q -T 120 -O "${sb_download_output}" "${sb_download_url}"
        ) >/dev/null 2>&1; then
            rm -f "${sb_download_output}" 2>/dev/null
            return 1
        fi
    else
        sb_log "找不到 curl 或 wget，无法更新订阅。"
        return 1
    fi

    sb_download_size=$(wc -c < "${sb_download_output}" 2>/dev/null)
    if ! sb_is_uint "${sb_download_size}" || [ "${sb_download_size}" -lt 8 ] || [ "${sb_download_size}" -gt 2097152 ]; then
        sb_log "订阅响应大小异常，已拒绝。"
        return 1
    fi
    if grep -qi '<!doctype\|<html' "${sb_download_output}" 2>/dev/null; then
        sb_log "订阅服务器返回了 HTML 页面，旧节点保持不变。"
        return 1
    fi
    chmod 600 "${sb_download_output}" 2>/dev/null
    return 0
}

URL1=$(sb_dbus_get sbx_sub_url_1)
URL2=$(sb_dbus_get sbx_sub_url_2)
if [ -z "${URL1}" ] && [ -z "${URL2}" ]; then
    sb_log "没有配置订阅地址。"
    dbus set singbox_sub_last_error="未配置订阅地址"
    dbus set singbox_last_error="未配置订阅地址"
    exit 1
fi

INPUT1=
INPUT2=
if [ -n "${URL1}" ]; then
    INPUT1="${WORK_DIR}/subscription-1.txt"
    sb_log "正在下载订阅 1（地址已隐藏）。"
    download_subscription "${URL1}" "${INPUT1}" || {
        sb_log "订阅 1 下载失败；旧节点保持不变。"
        dbus set singbox_sub_last_error="订阅 1 下载失败"
        dbus set singbox_last_error="订阅 1 下载失败"
        exit 1
    }
fi
if [ -n "${URL2}" ]; then
    INPUT2="${WORK_DIR}/subscription-2.txt"
    sb_log "正在下载订阅 2（地址已隐藏）。"
    download_subscription "${URL2}" "${INPUT2}" || {
        sb_log "订阅 2 下载失败；旧节点保持不变。"
        dbus set singbox_sub_last_error="订阅 2 下载失败"
        dbus set singbox_last_error="订阅 2 下载失败"
        exit 1
    }
fi

CANDIDATE_NODES="${WORK_DIR}/nodes.json"
CANDIDATE_CONFIG="${WORK_DIR}/config.json"
if [ -n "${INPUT1}" ] && [ -n "${INPUT2}" ]; then
    "${SB_HELPER}" parse -i "${INPUT1}" -i "${INPUT2}" -o "${CANDIDATE_NODES}" >> "${SB_LOG_FILE}" 2>&1
elif [ -n "${INPUT1}" ]; then
    "${SB_HELPER}" parse -i "${INPUT1}" -o "${CANDIDATE_NODES}" >> "${SB_LOG_FILE}" 2>&1
else
    "${SB_HELPER}" parse -i "${INPUT2}" -o "${CANDIDATE_NODES}" >> "${SB_LOG_FILE}" 2>&1
fi
if [ "$?" -ne 0 ]; then
    sb_log "订阅中没有可用节点或存在无法接受的格式；旧节点保持不变。"
    dbus set singbox_sub_last_error="订阅解析失败"
    dbus set singbox_last_error="订阅解析失败"
    exit 1
fi

"${SB_GENERATE}" "${CANDIDATE_NODES}" "${CANDIDATE_CONFIG}" || {
    dbus set singbox_sub_last_error="候选配置检查失败"
    dbus set singbox_last_error="候选配置检查失败"
    exit 1
}

SUB_HAD_NODES=0
SUB_HAD_CONFIG=0
[ -f "${SB_NODES_FILE}" ] && SUB_HAD_NODES=1
[ -f "${SB_CONFIG_FILE}" ] && SUB_HAD_CONFIG=1
if [ "${SUB_HAD_NODES}" = 1 ] && ! cp -f "${SB_NODES_FILE}" "${OLD_NODES}"; then
    sb_log "无法备份当前节点，订阅更新已取消。"
    dbus set singbox_sub_last_error="无法备份当前节点"
    dbus set singbox_last_error="无法备份当前节点"
    exit 1
fi
if [ "${SUB_HAD_CONFIG}" = 1 ] && ! cp -f "${SB_CONFIG_FILE}" "${OLD_CONFIG}"; then
    sb_log "无法备份当前配置，订阅更新已取消。"
    dbus set singbox_sub_last_error="无法备份当前配置"
    dbus set singbox_last_error="无法备份当前配置"
    exit 1
fi

SUB_COMMIT_PHASE=nodes-writing
if ! sb_atomic_copy "${CANDIDATE_NODES}" "${SB_NODES_FILE}" 600; then
    SUB_COMMIT_PHASE=none
    sb_log "无法提交候选节点，旧节点保持不变。"
    dbus set singbox_sub_last_error="无法提交候选节点"
    dbus set singbox_last_error="无法提交候选节点"
    exit 1
fi
SUB_COMMIT_PHASE=config-writing
if ! sb_atomic_copy "${CANDIDATE_CONFIG}" "${SB_CONFIG_FILE}" 600; then
    RESTORE_OLD_NODES_OK=1
    if [ -f "${OLD_NODES}" ]; then
        sb_atomic_copy "${OLD_NODES}" "${SB_NODES_FILE}" 600 || RESTORE_OLD_NODES_OK=0
    else
        rm -f "${SB_NODES_FILE}" 2>/dev/null || RESTORE_OLD_NODES_OK=0
    fi
    if [ "${RESTORE_OLD_NODES_OK}" != 1 ]; then
        SUB_COMMIT_PHASE=none
        sb_log "候选配置提交失败，且旧节点恢复失败；磁盘上可能存在节点/配置版本不一致，请勿启用并检查存储。"
        dbus set singbox_sub_last_error="候选配置提交失败，旧节点恢复失败"
        dbus set singbox_last_error="节点与配置可能不一致，请勿启用并检查存储"
        dbus set singbox_runtime_status="rollback-error"
        exit 1
    fi
    SUB_COMMIT_PHASE=none
    sb_log "无法提交候选配置，节点已恢复。"
    dbus set singbox_sub_last_error="无法提交候选配置"
    dbus set singbox_last_error="无法提交候选配置"
    exit 1
fi

"${SB_HELPER}" list --nodes "${SB_NODES_FILE}" --output "${SB_UPLOAD}/singbox_nodes.json" >/dev/null 2>&1 || true

if [ "$(sb_dbus_get singbox_enable)" = 1 ]; then
    sb_log "新订阅已通过检查，正在以故障直通方式重启。"
    if ! "${SB_SERVICE}" restart subscription >> "${SB_LOG_FILE}" 2>&1; then
        sb_log "新配置启动失败；先确认核心和规则完全停止，再尝试恢复旧文件。"
        if ! "${SB_SERVICE}" stop rollback-subscription >> "${SB_LOG_FILE}" 2>&1; then
            SUB_COMMIT_PHASE=none
            dbus set singbox_sub_last_error="新配置失败且未能安全停止核心，未恢复旧文件"
            dbus set singbox_last_error="保留新节点、新配置和现有核心供重试"
            dbus set singbox_runtime_status="rollback-error"
            exit 1
        fi

        dbus set singbox_enable=0
        ROLLBACK_FILES_OK=1
        if [ "${SUB_HAD_NODES}" = 1 ] && [ -f "${OLD_NODES}" ]; then
            sb_atomic_copy "${OLD_NODES}" "${SB_NODES_FILE}" 600 || ROLLBACK_FILES_OK=0
        elif [ "${SUB_HAD_NODES}" = 0 ]; then
            rm -f "${SB_NODES_FILE}" 2>/dev/null || ROLLBACK_FILES_OK=0
        else
            ROLLBACK_FILES_OK=0
        fi
        if [ "${SUB_HAD_CONFIG}" = 1 ] && [ -f "${OLD_CONFIG}" ]; then
            sb_atomic_copy "${OLD_CONFIG}" "${SB_CONFIG_FILE}" 600 || ROLLBACK_FILES_OK=0
        elif [ "${SUB_HAD_CONFIG}" = 0 ]; then
            rm -f "${SB_CONFIG_FILE}" 2>/dev/null || ROLLBACK_FILES_OK=0
        else
            ROLLBACK_FILES_OK=0
        fi

        if [ -r "${SB_NODES_FILE}" ]; then
            "${SB_HELPER}" list --nodes "${SB_NODES_FILE}" --output "${SB_UPLOAD}/singbox_nodes.json" >/dev/null 2>&1 || true
        else
            rm -f "${SB_UPLOAD}/singbox_nodes.json" 2>/dev/null
        fi

        if [ "${ROLLBACK_FILES_OK}" != 1 ]; then
            SUB_COMMIT_PHASE=none
            dbus set singbox_sub_last_error="新配置已停止，但旧节点或旧配置恢复失败"
            dbus set singbox_last_error="节点与配置可能不一致；插件已禁用并保持直连"
            dbus set singbox_runtime_status="rollback-error"
            exit 1
        fi

        ROLLBACK_MODE=$(sb_dbus_get singbox_applied_mode)
        [ -n "${ROLLBACK_MODE}" ] || ROLLBACK_MODE=$(sb_dbus_get singbox_mode)
        if [ "${SUB_HAD_CONFIG}" = 1 ] || [ "${ROLLBACK_MODE}" = direct ]; then
            dbus set singbox_enable=1
            if "${SB_SERVICE}" start rollback-subscription >> "${SB_LOG_FILE}" 2>&1; then
                SUB_COMMIT_PHASE=none
                dbus set singbox_sub_last_error="新配置启动失败，已在安全停止后恢复旧文件"
                dbus set singbox_last_error="新配置启动失败，已恢复旧状态"
                if [ "${ROLLBACK_MODE}" = direct ]; then
                    dbus set singbox_runtime_status="direct-bypass"
                else
                    dbus set singbox_runtime_status="rollback"
                fi
            else
                SUB_COMMIT_PHASE=none
                if "${SB_SERVICE}" stop rollback-subscription-old-start >> "${SB_LOG_FILE}" 2>&1; then
                    dbus set singbox_enable=0
                    dbus set singbox_sub_last_error="旧配置也未能启动"
                    dbus set singbox_last_error="旧配置也未能启动，当前保持直连"
                else
                    dbus set singbox_enable=1
                    dbus set singbox_sub_last_error="旧配置启动异常且未能安全停止"
                    dbus set singbox_last_error="保留旧文件和现有核心供重试"
                fi
                dbus set singbox_runtime_status="rollback-error"
            fi
        else
            SUB_COMMIT_PHASE=none
            dbus set singbox_enable=0
            dbus set singbox_sub_last_error="首次订阅的新配置启动失败"
            dbus set singbox_last_error="已安全停止并恢复无节点、无配置的直连状态"
            dbus set singbox_runtime_status="rollback-error"
        fi
        exit 1
    fi
fi
SUB_COMMIT_PHASE=none

NOW=$(date '+%s' 2>/dev/null)
dbus set singbox_sub_last_ok="${NOW:-0}"
dbus set singbox_sub_last_error=""
dbus set singbox_last_error=""
if [ "$(sb_dbus_get singbox_enable)" = 1 ]; then
    SUB_EFFECTIVE_MODE=$(sb_dbus_get singbox_applied_mode)
    [ -n "${SUB_EFFECTIVE_MODE}" ] || SUB_EFFECTIVE_MODE=$(sb_dbus_get singbox_mode)
    if [ "${SUB_EFFECTIVE_MODE}" = direct ]; then
        dbus set singbox_runtime_status="direct-bypass"
    else
        dbus set singbox_runtime_status="running"
    fi
else
    dbus set singbox_runtime_status="ready"
fi
sb_log "订阅更新成功；节点和配置已原子提交。"
exit 0
