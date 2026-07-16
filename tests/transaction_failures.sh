#!/bin/sh
set -eu

base=$(CDPATH= cd "$(dirname "$0")" && pwd)
plugin=${base}/../plugin/singbox
tmp=${TMPDIR:-/tmp}/singbox-transaction-test.$$

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

cleanup() {
    rm -rf "${tmp}"
}
trap cleanup 0 1 2 15

mkdir -p "${tmp}/mockbin" "${tmp}/root/configs/singbox" "${tmp}/runtime" "${tmp}/upload"
export TEST_ROOT=${tmp}/root
export TEST_MOCKBIN=${tmp}/mockbin
export TEST_DBUS_LOG=${tmp}/dbus.log
export TEST_GENERATE_MARKER=${tmp}/generate.called
export TEST_SERVICE_LOG=${tmp}/service.log
export TX_SIGNAL_MARKER=${tmp}/signal.sent

cat > "${tmp}/fake_base.sh" <<'EOF'
KSROOT=${TEST_ROOT}
SB_RUNTIME=${TEST_ROOT%/root}/runtime
SB_UPLOAD=${TEST_ROOT%/root}/upload
SB_LOG_FILE=${SB_UPLOAD}/singbox_log.txt
SB_CORE_LOG=${SB_UPLOAD}/singbox_core.log
SB_CONFIG_DIR=${TEST_ROOT}/configs/singbox
SB_NODES_FILE=${SB_CONFIG_DIR}/nodes.json
SB_CONFIG_FILE=${SB_CONFIG_DIR}/config.json
SB_SERVICE=${TEST_MOCKBIN}/service
SB_GENERATE=${TEST_MOCKBIN}/generate
SB_SUBSCRIBE=${TEST_MOCKBIN}/subscribe
SB_HELPER=${TEST_MOCKBIN}/helper
PATH=${TEST_MOCKBIN}:/usr/bin:/bin
export PATH

sb_ensure_dirs() {
    mkdir -p "${SB_RUNTIME}" "${SB_UPLOAD}" "${SB_CONFIG_DIR}"
    : >> "${SB_LOG_FILE}"
}
sb_log() {
    printf '%s\n' "$*" >> "${SB_LOG_FILE}"
}
sb_dbus_get() {
    dbus get "$1" 2>/dev/null
}
sb_normalize_settings() {
    SB_SNAPSHOT_MODE=$1
    SB_SNAPSHOT_SELECTED=$2
    SB_SNAPSHOT_UDP=$3
    SB_SNAPSHOT_LOG_LEVEL=$4
    case "${SB_SNAPSHOT_MODE}" in china_direct|global|direct) ;; *) SB_SNAPSHOT_MODE=china_direct ;; esac
    [ -n "${SB_SNAPSHOT_SELECTED}" ] || SB_SNAPSHOT_SELECTED=auto
    [ "${SB_SNAPSHOT_UDP}" = 1 ] || SB_SNAPSHOT_UDP=0
    case "${SB_SNAPSHOT_LOG_LEVEL}" in debug|info|warn|error) ;; *) SB_SNAPSHOT_LOG_LEVEL=warn ;; esac
}
sb_snapshot_public_settings() {
    sb_normalize_settings \
        "$(sb_dbus_get singbox_mode)" \
        "$(sb_dbus_get singbox_selected)" \
        "$(sb_dbus_get singbox_udp_enable)" \
        "$(sb_dbus_get singbox_log_level)"
}
sb_snapshot_applied_settings() {
    applied_mode=$(sb_dbus_get singbox_applied_mode)
    applied_selected=$(sb_dbus_get singbox_applied_selected)
    applied_udp=$(sb_dbus_get singbox_applied_udp_enable)
    applied_log=$(sb_dbus_get singbox_applied_log_level)
    [ -n "${applied_mode}" ] || applied_mode=$(sb_dbus_get singbox_mode)
    [ -n "${applied_selected}" ] || applied_selected=$(sb_dbus_get singbox_selected)
    [ -n "${applied_udp}" ] || applied_udp=$(sb_dbus_get singbox_udp_enable)
    [ -n "${applied_log}" ] || applied_log=$(sb_dbus_get singbox_log_level)
    sb_normalize_settings "${applied_mode}" "${applied_selected}" "${applied_udp}" "${applied_log}"
}
sb_publish_public_settings() {
    sb_normalize_settings "$1" "$2" "$3" "$4"
    dbus set "singbox_mode=${SB_SNAPSHOT_MODE}" || return 1
    dbus set "singbox_selected=${SB_SNAPSHOT_SELECTED}" || return 1
    dbus set "singbox_udp_enable=${SB_SNAPSHOT_UDP}" || return 1
    dbus set "singbox_log_level=${SB_SNAPSHOT_LOG_LEVEL}" || return 1
}
sb_commit_applied_settings() {
    sb_normalize_settings "$1" "$2" "$3" "$4"
    dbus set "singbox_applied_mode=${SB_SNAPSHOT_MODE}" || return 1
    dbus set "singbox_applied_selected=${SB_SNAPSHOT_SELECTED}" || return 1
    dbus set "singbox_applied_udp_enable=${SB_SNAPSHOT_UDP}" || return 1
    dbus set "singbox_applied_log_level=${SB_SNAPSHOT_LOG_LEVEL}" || return 1
    sb_publish_public_settings "${SB_SNAPSHOT_MODE}" "${SB_SNAPSHOT_SELECTED}" "${SB_SNAPSHOT_UDP}" "${SB_SNAPSHOT_LOG_LEVEL}"
}
sb_is_uint() {
    case "$1" in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac
}
sb_pick_exec() {
    printf '%s\n' "${TEST_MOCKBIN}/curl"
}
sb_lock_acquire() {
    mkdir "$1" 2>/dev/null || return 1
    printf '%s\n' "$$" > "$1/pid"
}
sb_lock_release() {
    [ "$(sed -n '1p' "$1/pid" 2>/dev/null)" = "$$" ] || return 0
    rm -f "$1/pid"
    rmdir "$1"
}
sb_atomic_copy() {
    source_file=$1
    target_file=$2
    target_mode=$3
    temp_file=${target_file}.new.$$
    cp -f "${source_file}" "${temp_file}" || return 1
    chmod "${target_mode}" "${temp_file}" || return 1
    mv -f "${temp_file}" "${target_file}"
}
sb_sync_schedule() { :; }
sb_finish_marker() { :; }
http_response() { :; }
EOF

cat > "${tmp}/mockbin/dbus" <<'EOF'
#!/bin/sh
case "${1:-}:${2:-}" in
    get:sbx_sub_url_1) printf '%s\n' 'https://subscription.invalid/token' ;;
    get:sbx_sub_url_2) printf '\n' ;;
    get:singbox_enable) printf '%s\n' "${TEST_ENABLE:-0}" ;;
    get:singbox_mode) printf '%s\n' "${TEST_MODE:-global}" ;;
    get:singbox_selected) printf '%s\n' "${TEST_SELECTED:-auto}" ;;
    get:singbox_udp_enable) printf '%s\n' "${TEST_UDP:-0}" ;;
    get:singbox_log_level) printf '%s\n' "${TEST_LOG_LEVEL:-warn}" ;;
    get:singbox_applied_mode) printf '%s\n' "${TEST_APPLIED_MODE:-${TEST_MODE:-global}}" ;;
    get:singbox_applied_selected) printf '%s\n' "${TEST_APPLIED_SELECTED:-${TEST_SELECTED:-auto}}" ;;
    get:singbox_applied_udp_enable) printf '%s\n' "${TEST_APPLIED_UDP:-${TEST_UDP:-0}}" ;;
    get:singbox_applied_log_level) printf '%s\n' "${TEST_APPLIED_LOG_LEVEL:-${TEST_LOG_LEVEL:-warn}}" ;;
    get:*) printf '\n' ;;
    set:*) printf '%s\n' "${2:-}" >> "${TEST_DBUS_LOG}" ;;
    *) exit 1 ;;
esac
EOF

cat > "${tmp}/mockbin/cp" <<'EOF'
#!/bin/sh
source_file=${2:-}
target_file=${3:-}
case "${TX_FAIL_BACKUP:-0}:${target_file}" in
    1:*config.backup.*) exit 1 ;;
esac
if [ "${TX_FAIL_CONFIG_COMMIT:-0}" = 1 ]; then
    case "${target_file}" in */config.json.new.*) exit 1 ;; esac
fi
if [ "${TX_FAIL_NODE_RESTORE:-0}" = 1 ]; then
    case "${source_file}" in */nodes.old) exit 1 ;; esac
fi
exec /usr/bin/cp "$@"
EOF

cat > "${tmp}/mockbin/curl" <<'EOF'
#!/bin/sh
output=
saw_secure_redirect=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        --proto-redir)
            shift
            [ "${1:-}" = '=https' ] || exit 1
            saw_secure_redirect=1
            ;;
        -o)
            shift
            output=$1
            ;;
    esac
    shift
done
[ -n "${output}" ] && [ "${saw_secure_redirect}" = 1 ] || exit 1
printf '%s\n' 'mock-subscription-payload' > "${output}"
EOF

cat > "${tmp}/mockbin/mv" <<'EOF'
#!/bin/sh
target_file=${3:-}
/usr/bin/mv "$@" || exit 1
if [ "${TX_SIGNAL_CONFIG_COMMIT:-0}" = 1 ] && [ ! -e "${TX_SIGNAL_MARKER}" ]; then
    case "${target_file}" in
        */config.json)
            : > "${TX_SIGNAL_MARKER}"
            kill -TERM "${PPID}"
            ;;
    esac
fi
exit 0
EOF

cat > "${tmp}/mockbin/helper" <<'EOF'
#!/bin/sh
output=
while [ "$#" -gt 0 ]; do
    case "$1" in
        -o|--output) shift; output=$1 ;;
    esac
    shift
done
[ -n "${output}" ] || exit 1
printf '%s\n' '{"count":1,"nodes":[{"tag":"new"}]}' > "${output}"
EOF

cat > "${tmp}/mockbin/generate" <<'EOF'
#!/bin/sh
printf '%s|%s|%s|%s\n' "${SBX_MODE_OVERRIDE:-}" "${SBX_SELECTED_OVERRIDE:-}" \
    "${SBX_UDP_OVERRIDE:-}" "${SBX_LOG_LEVEL_OVERRIDE:-}" > "${TEST_GENERATE_MARKER}"
printf '%s\n' '{"new":"config"}' > "$2"
EOF

cat > "${tmp}/mockbin/service" <<'EOF'
#!/bin/sh
printf '%s|%s\n' "${1:-}" "${2:-}" >> "${TEST_SERVICE_LOG}"
case "${1:-}" in
    status)
        if [ "${TEST_STATUS_RUNNING:-0}" = 1 ]; then
            printf '%s\n' 'core=running:4242' 'network=attached-tcp-only:br0' 'health=normal'
        else
            printf '%s\n' 'core=stopped' 'network=direct'
        fi
        ;;
    stop)
        [ "${TEST_SERVICE_FAIL_STOP:-0}" != 1 ]
        ;;
    start|restart)
        case "${2:-}" in
            webui|subscription) [ "${TEST_SERVICE_FAIL_PRIMARY:-0}" != 1 ] ;;
            rollback-*) [ "${TEST_SERVICE_FAIL_ROLLBACK_START:-0}" != 1 ] ;;
            *) exit 0 ;;
        esac
        ;;
    *) exit 0 ;;
esac
EOF

cat > "${tmp}/mockbin/subscribe" <<'EOF'
#!/bin/sh
exit 0
EOF

chmod 755 "${tmp}/mockbin/"*
awk -v source_line=". ${tmp}/fake_base.sh" 'NR == 3 { print source_line; next } { print }' \
    "${plugin}/scripts/singbox_config.sh" > "${tmp}/config.sh"
awk -v source_line=". ${tmp}/fake_base.sh" 'NR == 3 { print source_line; next } { print }' \
    "${plugin}/scripts/singbox_subscribe.sh" > "${tmp}/subscribe.sh"

export TEST_MODE=global
export TEST_SELECTED=auto
export TEST_UDP=0
export TEST_LOG_LEVEL=warn
export TEST_APPLIED_MODE=global
export TEST_APPLIED_SELECTED=auto
export TEST_APPLIED_UDP=0
export TEST_APPLIED_LOG_LEVEL=warn
export TEST_STATUS_RUNNING=0
export TEST_SERVICE_FAIL_PRIMARY=0
export TEST_SERVICE_FAIL_STOP=0
export TEST_SERVICE_FAIL_ROLLBACK_START=0

printf '%s\n' 'old-config' > "${tmp}/root/configs/singbox/config.json"
printf '%s\n' 'old-nodes' > "${tmp}/root/configs/singbox/nodes.json"
: > "${TEST_DBUS_LOG}"
rm -f "${TEST_GENERATE_MARKER}"
export TX_FAIL_BACKUP=1
export TX_FAIL_CONFIG_COMMIT=0
export TX_FAIL_NODE_RESTORE=0
export TEST_ENABLE=1
sh "${tmp}/config.sh" '' apply >/dev/null 2>&1
actual_config=$(sed -n '1p' "${tmp}/root/configs/singbox/config.json" 2>/dev/null)
[ "${actual_config}" = old-config ] || fail "backup failure changed live config: ${actual_config:-missing}"
[ ! -e "${TEST_GENERATE_MARKER}" ] || fail "generator ran after backup failure"
grep -F 'singbox_runtime_status=backup-error' "${TEST_DBUS_LOG}" >/dev/null || fail "backup failure status missing"
printf '%s\n' 'PASS: config backup failure aborts before generation or commit'

rm -rf "${tmp}/runtime/"*
printf '%s\n' 'old-config' > "${tmp}/root/configs/singbox/config.json"
printf '%s\n' 'old-nodes' > "${tmp}/root/configs/singbox/nodes.json"
: > "${TEST_DBUS_LOG}"
: > "${tmp}/upload/singbox_log.txt"
export TX_FAIL_BACKUP=0
export TX_FAIL_CONFIG_COMMIT=1
export TX_FAIL_NODE_RESTORE=1
export TEST_ENABLE=0
export TX_SIGNAL_CONFIG_COMMIT=0
if sh "${tmp}/subscribe.sh" manual >/dev/null 2>&1; then
    fail "subscription mixed-state fault unexpectedly succeeded"
fi
[ "$(sed -n '1p' "${tmp}/root/configs/singbox/config.json")" = old-config ] || fail "failed candidate commit changed old config"
grep -F 'singbox_runtime_status=rollback-error' "${TEST_DBUS_LOG}" >/dev/null || fail "node restore failure status missing"
grep -F '旧节点恢复失败' "${TEST_DBUS_LOG}" >/dev/null || fail "node restore failure DBus diagnostic missing"
grep -F '节点/配置版本不一致' "${tmp}/upload/singbox_log.txt" >/dev/null || fail "node restore failure log missing"
printf '%s\n' 'PASS: failed config commit reports failed node rollback as mixed-state error'

rm -rf "${tmp}/runtime/"*
printf '%s\n' 'old-config' > "${tmp}/root/configs/singbox/config.json"
printf '%s\n' 'old-nodes' > "${tmp}/root/configs/singbox/nodes.json"
: > "${TEST_DBUS_LOG}"
: > "${TEST_SERVICE_LOG}"
rm -f "${TX_SIGNAL_MARKER}"
export TX_FAIL_BACKUP=0
export TX_FAIL_CONFIG_COMMIT=0
export TX_FAIL_NODE_RESTORE=0
export TX_SIGNAL_CONFIG_COMMIT=1
export TEST_ENABLE=1
if sh "${tmp}/config.sh" '' apply >/dev/null 2>&1; then
    fail "signalled config apply unexpectedly succeeded"
fi
[ "$(sed -n '1p' "${tmp}/root/configs/singbox/config.json")" = old-config ] || fail "signalled apply did not restore old config"
grep -F 'stop|interrupted-apply' "${TEST_SERVICE_LOG}" >/dev/null || fail "signalled apply did not stop before rollback"
grep -F 'singbox_enable=0' "${TEST_DBUS_LOG}" >/dev/null || fail "signalled apply did not publish fail-open disable"
grep -F 'singbox_runtime_status=interrupted' "${TEST_DBUS_LOG}" >/dev/null || fail "signalled apply status missing"
printf '%s\n' 'PASS: signal after config commit stops service and restores old file'

rm -rf "${tmp}/runtime/"*
printf '%s\n' 'old-config' > "${tmp}/root/configs/singbox/config.json"
printf '%s\n' 'old-nodes' > "${tmp}/root/configs/singbox/nodes.json"
: > "${TEST_DBUS_LOG}"
: > "${TEST_SERVICE_LOG}"
: > "${tmp}/upload/singbox_log.txt"
rm -f "${TX_SIGNAL_MARKER}"
export TEST_ENABLE=1
if sh "${tmp}/subscribe.sh" manual >/dev/null 2>&1; then
    fail "signalled subscription unexpectedly succeeded"
fi
[ "$(sed -n '1p' "${tmp}/root/configs/singbox/config.json")" = old-config ] || fail "signalled subscription did not restore old config"
[ "$(sed -n '1p' "${tmp}/root/configs/singbox/nodes.json")" = old-nodes ] || fail "signalled subscription did not restore old nodes"
grep -F 'stop|interrupted-subscription' "${TEST_SERVICE_LOG}" >/dev/null || fail "signalled subscription did not stop before rollback"
grep -F 'singbox_runtime_status=interrupted' "${TEST_DBUS_LOG}" >/dev/null || fail "signalled subscription status missing"
printf '%s\n' 'PASS: signal between subscription commit and restart restores both old files'

rm -rf "${tmp}/runtime/"*
printf '%s\n' 'old-config' > "${tmp}/root/configs/singbox/config.json"
printf '%s\n' 'old-nodes' > "${tmp}/root/configs/singbox/nodes.json"
: > "${TEST_DBUS_LOG}"
: > "${TEST_SERVICE_LOG}"
rm -f "${TX_SIGNAL_MARKER}"
export TX_SIGNAL_CONFIG_COMMIT=0
export TEST_MODE=global
export TEST_ENABLE=1
export TEST_STATUS_RUNNING=1
export TEST_SERVICE_FAIL_PRIMARY=1
export TEST_SERVICE_FAIL_STOP=1
sh "${tmp}/config.sh" '' apply >/dev/null 2>&1
[ "$(sed -n '1p' "${tmp}/root/configs/singbox/config.json")" = '{"new":"config"}' ] || fail "config stop failure restored old disk under an unknown core"
primary_line=$(grep -nF 'restart|webui' "${TEST_SERVICE_LOG}" | sed -n '1s/:.*//p')
stop_line=$(grep -nF 'stop|rollback-apply' "${TEST_SERVICE_LOG}" | sed -n '1s/:.*//p')
[ "${primary_line}" -lt "${stop_line}" ] || fail "config rollback stop was not attempted after primary failure"
grep -Fx 'singbox_runtime_status=rollback-error' "${TEST_DBUS_LOG}" >/dev/null || fail "config stop failure rollback-error missing"
if grep -Fx 'singbox_runtime_status=rollback' "${TEST_DBUS_LOG}" >/dev/null; then
    fail "config stop failure falsely reported rollback success"
fi
printf '%s\n' 'PASS: config rollback keeps new disk when the failed restart cannot be stopped'

rm -rf "${tmp}/runtime/"*
printf '%s\n' 'old-config' > "${tmp}/root/configs/singbox/config.json"
printf '%s\n' 'old-nodes' > "${tmp}/root/configs/singbox/nodes.json"
: > "${TEST_DBUS_LOG}"
: > "${TEST_SERVICE_LOG}"
export TEST_SERVICE_FAIL_STOP=0
sh "${tmp}/config.sh" '' apply >/dev/null 2>&1
[ "$(sed -n '1p' "${tmp}/root/configs/singbox/config.json")" = old-config ] || fail "config safe rollback did not restore old disk"
stop_line=$(grep -nF 'stop|rollback-apply' "${TEST_SERVICE_LOG}" | sed -n '1s/:.*//p')
rollback_start_line=$(grep -nF 'start|rollback-apply' "${TEST_SERVICE_LOG}" | sed -n '1s/:.*//p')
[ "${stop_line}" -lt "${rollback_start_line}" ] || fail "config restored/restarted before rollback stop"
grep -Fx 'singbox_runtime_status=rollback' "${TEST_DBUS_LOG}" >/dev/null || fail "config safe rollback success missing"
printf '%s\n' 'PASS: config rollback restores and starts old config only after a confirmed stop'

rm -rf "${tmp}/runtime/"*
printf '%s\n' 'old-config' > "${tmp}/root/configs/singbox/config.json"
: > "${TEST_DBUS_LOG}"
: > "${TEST_SERVICE_LOG}"
rm -f "${TEST_GENERATE_MARKER}"
export TEST_ENABLE=1
export TEST_STATUS_RUNNING=1
export TEST_SERVICE_FAIL_PRIMARY=0
export TEST_SERVICE_FAIL_STOP=0
export TEST_MODE=global
export TEST_SELECTED=requested-node
export TEST_UDP=1
export TEST_LOG_LEVEL=debug
export TEST_APPLIED_MODE=china_direct
export TEST_APPLIED_SELECTED=old-node
export TEST_APPLIED_UDP=0
export TEST_APPLIED_LOG_LEVEL=warn
sh "${tmp}/config.sh" '' apply >/dev/null 2>&1
[ "$(sed -n '1p' "${tmp}/root/configs/singbox/config.json")" = '{"new":"config"}' ] || fail "successful apply did not commit new config"
[ "$(sed -n '1p' "${TEST_GENERATE_MARKER}")" = 'global|requested-node|1|debug' ] || fail "generator did not receive requested setting overrides"
grep -Fx 'singbox_applied_mode=global' "${TEST_DBUS_LOG}" >/dev/null || fail "successful apply did not commit applied mode"
grep -Fx 'singbox_applied_selected=requested-node' "${TEST_DBUS_LOG}" >/dev/null || fail "successful apply did not commit applied selected node"
grep -Fx 'singbox_applied_udp_enable=1' "${TEST_DBUS_LOG}" >/dev/null || fail "successful apply did not commit applied UDP state"
printf '%s\n' 'PASS: successful apply commits requested settings only after core/rules success'

rm -rf "${tmp}/runtime/"*
printf '%s\n' 'old-config' > "${tmp}/root/configs/singbox/config.json"
: > "${TEST_DBUS_LOG}"
: > "${TEST_SERVICE_LOG}"
export TEST_SERVICE_FAIL_PRIMARY=1
export TEST_SERVICE_FAIL_STOP=0
sh "${tmp}/config.sh" '' apply >/dev/null 2>&1
[ "$(sed -n '1p' "${tmp}/root/configs/singbox/config.json")" = old-config ] || fail "failed setting apply did not restore old config"
for expected in \
    'singbox_applied_mode=china_direct' \
    'singbox_applied_selected=old-node' \
    'singbox_applied_udp_enable=0' \
    'singbox_applied_log_level=warn' \
    'singbox_mode=china_direct' \
    'singbox_selected=old-node' \
    'singbox_udp_enable=0' \
    'singbox_log_level=warn'
do
    grep -Fx "${expected}" "${TEST_DBUS_LOG}" >/dev/null || fail "safe rollback did not restore ${expected}"
done
printf '%s\n' 'PASS: safe rollback restores last-applied settings with the old config'

rm -rf "${tmp}/runtime/"*
printf '%s\n' 'old-config' > "${tmp}/root/configs/singbox/config.json"
: > "${TEST_DBUS_LOG}"
: > "${TEST_SERVICE_LOG}"
export TEST_SERVICE_FAIL_STOP=1
sh "${tmp}/config.sh" '' apply >/dev/null 2>&1
[ "$(sed -n '1p' "${tmp}/root/configs/singbox/config.json")" = '{"new":"config"}' ] || fail "ambiguous rollback unexpectedly rewrote new disk"
grep -Fx 'singbox_applied_udp_enable=0' "${TEST_DBUS_LOG}" >/dev/null || fail "ambiguous restart did not retain conservative prior UDP truth"
grep -Fx 'singbox_udp_enable=0' "${TEST_DBUS_LOG}" >/dev/null || fail "ambiguous restart did not restore public UDP state"
grep -Fx 'singbox_runtime_status=rollback-error' "${TEST_DBUS_LOG}" >/dev/null || fail "ambiguous restart recovery marker missing"
printf '%s\n' 'PASS: ambiguous restart keeps new disk but retains conservative applied settings'

rm -rf "${tmp}/runtime/"*
printf '%s\n' 'old-config' > "${tmp}/root/configs/singbox/config.json"
: > "${TEST_DBUS_LOG}"
: > "${TEST_SERVICE_LOG}"
rm -f "${TEST_GENERATE_MARKER}"
export TEST_ENABLE=0
export TEST_SERVICE_FAIL_PRIMARY=0
export TEST_SERVICE_FAIL_STOP=1
sh "${tmp}/config.sh" '' apply >/dev/null 2>&1
[ "$(sed -n '1p' "${tmp}/root/configs/singbox/config.json")" = old-config ] || fail "failed disable rewrote retained config"
[ ! -e "${TEST_GENERATE_MARKER}" ] || fail "failed disable unexpectedly generated a new config"
grep -Fx 'singbox_udp_enable=0' "${TEST_DBUS_LOG}" >/dev/null || fail "failed disable did not restore last-applied public settings"
printf '%s\n' 'PASS: failed disable leaves disk untouched and restores last-applied settings'

rm -rf "${tmp}/runtime/"*
printf '%s\n' 'old-config' > "${tmp}/root/configs/singbox/config.json"
printf '%s\n' 'old-nodes' > "${tmp}/root/configs/singbox/nodes.json"
: > "${TEST_DBUS_LOG}"
: > "${TEST_SERVICE_LOG}"
: > "${tmp}/upload/singbox_log.txt"
export TEST_SERVICE_FAIL_STOP=1
export TEST_SERVICE_FAIL_PRIMARY=1
export TEST_ENABLE=1
export TEST_APPLIED_MODE=global
if sh "${tmp}/subscribe.sh" manual >/dev/null 2>&1; then
    fail "subscription restart/stop double failure unexpectedly succeeded"
fi
[ "$(sed -n '1p' "${tmp}/root/configs/singbox/config.json")" = '{"new":"config"}' ] || fail "subscription stop failure restored old config under an unknown core"
grep -F '"tag":"new"' "${tmp}/root/configs/singbox/nodes.json" >/dev/null || fail "subscription stop failure restored old nodes under an unknown core"
primary_line=$(grep -nF 'restart|subscription' "${TEST_SERVICE_LOG}" | sed -n '1s/:.*//p')
stop_line=$(grep -nF 'stop|rollback-subscription' "${TEST_SERVICE_LOG}" | sed -n '1s/:.*//p')
[ "${primary_line}" -lt "${stop_line}" ] || fail "subscription rollback stop was not attempted after restart failure"
grep -Fx 'singbox_runtime_status=rollback-error' "${TEST_DBUS_LOG}" >/dev/null || fail "subscription stop failure rollback-error missing"
if grep -Fx 'singbox_runtime_status=rollback' "${TEST_DBUS_LOG}" >/dev/null; then
    fail "subscription stop failure falsely reported rollback success"
fi
printf '%s\n' 'PASS: subscription rollback keeps new files when the failed restart cannot be stopped'

rm -rf "${tmp}/runtime/"*
rm -f "${tmp}/root/configs/singbox/config.json" "${tmp}/root/configs/singbox/nodes.json"
: > "${TEST_DBUS_LOG}"
: > "${TEST_SERVICE_LOG}"
: > "${tmp}/upload/singbox_log.txt"
export TEST_MODE=direct
export TEST_APPLIED_MODE=direct
export TEST_STATUS_RUNNING=0
export TEST_SERVICE_FAIL_STOP=0
if sh "${tmp}/subscribe.sh" manual >/dev/null 2>&1; then
    fail "direct subscription primary failure unexpectedly returned success"
fi
[ ! -e "${tmp}/root/configs/singbox/config.json" ] || fail "direct rollback did not restore absent old config"
[ ! -e "${tmp}/root/configs/singbox/nodes.json" ] || fail "direct rollback did not restore absent old nodes"
grep -F 'start|rollback-subscription' "${TEST_SERVICE_LOG}" >/dev/null || fail "direct rollback did not re-enter bypass"
grep -Fx 'singbox_runtime_status=direct-bypass' "${TEST_DBUS_LOG}" >/dev/null || fail "direct rollback was not reported as healthy bypass"
printf '%s\n' 'PASS: direct rollback succeeds without old nodes/config after confirmed stop'

printf '%s\n' 'All transaction failure-injection tests passed.'
