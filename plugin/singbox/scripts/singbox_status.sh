#!/bin/sh

. /koolshare/scripts/singbox_base.sh

REQUEST_ID=$1
sb_ensure_dirs >/dev/null 2>&1

STATUS_OUTPUT=$("${SB_SERVICE}" status 2>/dev/null)
CORE_STATE=$(printf '%s\n' "${STATUS_OUTPUT}" | sed -n 's/^core=//p')
NETWORK_STATE=$(printf '%s\n' "${STATUS_OUTPUT}" | sed -n 's/^network=//p')
MODE_STATE=$(printf '%s\n' "${STATUS_OUTPUT}" | sed -n 's/^mode=//p')
HEALTH_STATE=$(printf '%s\n' "${STATUS_OUTPUT}" | sed -n 's/^health=//p')
RUNNING=0
PID=
case "${CORE_STATE}" in
    running:*)
        RUNNING=1
        PID=${CORE_STATE#running:}
        ;;
esac
[ -n "${NETWORK_STATE}" ] || NETWORK_STATE=direct
[ -n "${MODE_STATE}" ] || MODE_STATE=china_direct
[ -n "${HEALTH_STATE}" ] || HEALTH_STATE=normal

if [ -x "${SB_HELPER}" ] && [ -r "${SB_NODES_FILE}" ]; then
    "${SB_HELPER}" list --nodes "${SB_NODES_FILE}" --output "${SB_UPLOAD}/singbox_nodes.json" >/dev/null 2>&1 || true
fi
NODE_COUNT=$(sed -n 's/.*"count":[[:space:]]*\([0-9][0-9]*\).*/\1/p' "${SB_UPLOAD}/singbox_nodes.json" 2>/dev/null | sed -n '1p')
[ -n "${NODE_COUNT}" ] || NODE_COUNT=0

CORE_VERSION=$(sb_dbus_get singbox_core_version)
RUNTIME_STATUS=$(sb_dbus_get singbox_runtime_status)
LAST_ERROR=$(sb_dbus_get singbox_last_error)
[ -n "${RUNTIME_STATUS}" ] || RUNTIME_STATUS=stopped
if [ "${HEALTH_STATE}" = direct-bypass ] && [ "${MODE_STATE}" = direct ] && \
   [ "${RUNNING}" = 0 ] && [ "${NETWORK_STATE}" = direct ]; then
    RUNTIME_STATUS=direct-bypass
    LAST_ERROR=
fi

json_escape() {
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g; s/[[:cntrl:]]//g'
}

INNER_RESPONSE="{\"running\":${RUNNING},\"pid\":\"$(json_escape "${PID}")\",\"core_version\":\"$(json_escape "${CORE_VERSION}")\",\"runtime_status\":\"$(json_escape "${RUNTIME_STATUS}")\",\"mode\":\"$(json_escape "${MODE_STATE}")\",\"health\":\"$(json_escape "${HEALTH_STATE}")\",\"network\":\"$(json_escape "${NETWORK_STATE}")\",\"node_count\":${NODE_COUNT},\"last_error\":\"$(json_escape "${LAST_ERROR}")\"}"
# rogsoft httpdb wraps /_resp/ payloads with {"result": "%s"} without
# escaping them. Escape the complete inner JSON once more so the HTTP response
# remains valid JSON and response.result is a JSON string for the WebUI parser.
RESPONSE=$(printf '%s' "${INNER_RESPONSE}" | sed 's/\\/\\\\/g; s/"/\\"/g; s/[[:cntrl:]]//g')
http_response "${RESPONSE}"
exit 0
