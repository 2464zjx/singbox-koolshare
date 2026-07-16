#!/bin/sh

. /koolshare/scripts/singbox_base.sh

NODES_PATH=${1:-${SB_NODES_FILE}}
OUTPUT_PATH=${2:-${SB_RUNTIME}/config.candidate.json}

sb_ensure_dirs || exit 1
[ -x "${SB_HELPER}" ] || {
    sb_log "订阅转换器不可执行。"
    exit 1
}
[ -x "${SB_CORE}" ] || {
    sb_log "sing-box 核心不可执行。"
    exit 1
}
[ -r "${NODES_PATH}" ] || {
    sb_log "尚无有效节点；请先更新订阅。"
    exit 1
}

if [ -n "${SBX_MODE_OVERRIDE+x}" ]; then
    MODE=${SBX_MODE_OVERRIDE}
else
    MODE=$(sb_dbus_get singbox_applied_mode)
    [ -n "${MODE}" ] || MODE=$(sb_dbus_get singbox_mode)
fi
case "${MODE}" in
    china_direct|global|direct) ;;
    *) MODE=china_direct ;;
esac

if [ -n "${SBX_SELECTED_OVERRIDE+x}" ]; then
    SELECTED=${SBX_SELECTED_OVERRIDE}
else
    SELECTED=$(sb_dbus_get singbox_applied_selected)
    [ -n "${SELECTED}" ] || SELECTED=$(sb_dbus_get singbox_selected)
fi
[ -n "${SELECTED}" ] || SELECTED=auto

if [ -n "${SBX_LOG_LEVEL_OVERRIDE+x}" ]; then
    LOG_LEVEL=${SBX_LOG_LEVEL_OVERRIDE}
else
    LOG_LEVEL=$(sb_dbus_get singbox_applied_log_level)
    [ -n "${LOG_LEVEL}" ] || LOG_LEVEL=$(sb_dbus_get singbox_log_level)
fi
case "${LOG_LEVEL}" in
    debug|info|warn|error) ;;
    *) LOG_LEVEL=warn ;;
esac

UDP_FLAG=false
if [ -n "${SBX_UDP_OVERRIDE+x}" ]; then
    [ "${SBX_UDP_OVERRIDE}" = 1 ] && UDP_FLAG=true
else
    APPLIED_UDP=$(sb_dbus_get singbox_applied_udp_enable)
    [ -n "${APPLIED_UDP}" ] || APPLIED_UDP=$(sb_dbus_get singbox_udp_enable)
    [ "${APPLIED_UDP}" = 1 ] && UDP_FLAG=true
fi

rm -f "${OUTPUT_PATH}" 2>/dev/null
"${SB_HELPER}" build \
    --nodes "${NODES_PATH}" \
    --output "${OUTPUT_PATH}" \
    --mode "${MODE}" \
    --selected "${SELECTED}" \
    --tcp-port 12345 \
    --udp-port 12346 \
    --udp="${UDP_FLAG}" \
    --rules-dir "${SB_DATA}/rules" \
    --runtime-dir "${SB_RUNTIME}" \
    --log "${SB_CORE_LOG}" \
    --log-level "${LOG_LEVEL}" >> "${SB_LOG_FILE}" 2>&1 || {
        sb_log "生成候选配置失败。"
        rm -f "${OUTPUT_PATH}" 2>/dev/null
        exit 1
    }

chmod 600 "${OUTPUT_PATH}" 2>/dev/null
CHECK_LOG="${SB_RUNTIME}/check.$$"
rm -f "${CHECK_LOG}" 2>/dev/null
"${SB_CORE}" check -c "${OUTPUT_PATH}" > "${CHECK_LOG}" 2>&1 || {
    sb_log "sing-box 拒绝候选配置；当前配置未改动。"
    rm -f "${OUTPUT_PATH}" "${CHECK_LOG}" 2>/dev/null
    exit 1
}
rm -f "${CHECK_LOG}" 2>/dev/null

sb_log "候选配置检查通过。"
exit 0
