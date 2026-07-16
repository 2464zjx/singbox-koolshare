#!/bin/sh
set -u

base=$(CDPATH= cd "$(dirname "$0")" && pwd)
project=$(CDPATH= cd "${base}/../.." && pwd)
script=${project}/plugin/singbox/scripts/singbox_service.sh
install_script=${project}/plugin/singbox/install.sh
uninstall_script=${project}/plugin/singbox/uninstall.sh
mockbin=${base}/mockbin
tmp=${TMPDIR:-/tmp}/singbox-lifecycle-test.$$

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

pass() {
    printf 'PASS: %s\n' "$*"
}

cleanup_processes() {
    for pid_file in "${tmp}/runtime/sing-box.pid" "${tmp}/runtime/watchdog.pid"
    do
        pid=$(sed -n '1p' "${pid_file}" 2>/dev/null)
        case "${pid}" in ''|*[!0-9]*) ;; *) kill -9 "${pid}" 2>/dev/null || true ;; esac
    done
}

cleanup() {
    cleanup_processes
    rm -rf "${tmp}"
}
trap cleanup 0 1 2 15

reset_fixture() {
    cleanup_processes
    rm -rf "${tmp}"
    mkdir -p "${tmp}/state" "${tmp}/runtime" "${tmp}/root/configs/singbox"
    : > "${tmp}/state/commands.log"
    : > "${tmp}/state/events.log"
    : > "${tmp}/state/iptables.chains"
    : > "${tmp}/state/iptables.rules"
    : > "${tmp}/state/ip.rule"
    : > "${tmp}/state/ip.route"
    printf '{}\n' > "${tmp}/root/configs/singbox/config.json"
    printf '203.0.113.9\n8.8.4.4\n' > "${tmp}/runtime/node_ipv4.txt"
    printf 'TPROXY\n' > "${tmp}/state/targets"
    printf 'socket\n' > "${tmp}/state/matches"
    printf '/dev/mock /jffs ext4 rw 0 0\n/dev/mock /tmp/mnt/l ext4 rw 0 0\n/dev/other /tmp/mnt/other ext4 rw 0 0\n' > "${tmp}/state/mounts"
    cp /usr/bin/sleep "${tmp}/core-runner" || fail "copy unique core runner"
    chmod 755 "${tmp}/core-runner"

    export MOCK_STATE=${tmp}/state
    export MOCK_LOG=${tmp}/state/commands.log
    export MOCK_EVENTS=${tmp}/state/events.log
    export MOCK_CORE_EXEC=${tmp}/core-runner
    export MOCK_DBUS_ENABLE=1
    export MOCK_DBUS_UDP=0
    export MOCK_DBUS_MODE=global
    unset MOCK_DBUS_APPLIED_UDP MOCK_DBUS_APPLIED_MODE
    export MOCK_NVRAM_PRODUCTID=RT-AX86U_PRO
    export MOCK_NVRAM_FIRMVER=3.0.0.6
    export MOCK_NVRAM_BUILDNO=102.7
    export MOCK_NVRAM_EXTENDNO=2
    export MOCK_UNAME_MACHINE=aarch64
    export MOCK_UNAME_RELEASE=4.19.183
    export SB_ROOT=${tmp}/root
    export SB_DATA_ROOT=${tmp}/root/singbox
    export SB_RUNTIME=${tmp}/runtime
    export SB_BIN=${mockbin}/sing-box
    export SB_CONFIG=${tmp}/root/configs/singbox/config.json
    export SB_NODE_IPS_FILE=${tmp}/runtime/node_ipv4.txt
    export SB_CORE_LOG=${tmp}/core.log
    export SB_IPTABLES=${mockbin}/iptables
    export SB_IP=${mockbin}/ip
    export SB_NVRAM=${mockbin}/nvram
    export SB_UNAME=${mockbin}/uname
    export SB_DBUS=${mockbin}/dbus
    export SB_MODPROBE=/does/not/exist
    export SB_INSMOD=/does/not/exist
    export SB_LSMOD=/does/not/exist
    export SB_READLINK=/usr/bin/readlink
    export SB_IPSET=/does/not/exist
    export SB_EXPECTED_EXE=${tmp}/core-runner
    export SB_IPTABLES_TARGETS_FILE=${tmp}/state/targets
    export SB_IPTABLES_MATCHES_FILE=${tmp}/state/matches
    export SB_MOUNTS_FILE=${tmp}/state/mounts
    export SB_LAN_IFNAME=br0
    export SB_ROUTER_IPV4=192.168.50.1
    export SB_CORE_START_WAIT=1
    export SB_CORE_STOP_WAIT=2
    export SB_WATCHDOG_INTERVAL=1
    export SB_WATCHDOG_CLEANUP_INTERVAL=1
    export SB_CORE_LOG_CHECK_TICKS=30
    export SB_CORE_LOG_MAX_BYTES=1048576
    export SB_CORE_LOG_KEEP_BYTES=524288
}

assert_contains() {
    grep -F "$2" "$1" >/dev/null 2>&1 || fail "$1 lacks: $2"
}

assert_empty() {
    [ ! -s "$1" ] || fail "$1 is not empty"
}

chmod 755 "${mockbin}"/* "${script}"
sh -n "${script}" || fail "service POSIX syntax"
sh -n "${install_script}" || fail "install POSIX syntax"
sh -n "${uninstall_script}" || fail "uninstall POSIX syntax"
for hook in "${project}"/plugin/singbox/init.d/*.sh "${project}"/plugin/singbox/scripts/singbox_hook.sh
do
    sh -n "${hook}" || fail "hook POSIX syntax: ${hook}"
done
pass "POSIX sh syntax"

if grep -v '^[[:space:]]*#' "${script}" | grep -E 'ip6tables|-[[:space:]]*F[[:space:]]+(PREROUTING|INPUT|OUTPUT|FORWARD|POSTROUTING)|nvram[[:space:]]+(set|commit)|command -v|killall' >/dev/null 2>&1; then
    fail "forbidden global network/process operation found"
fi
grep -F 'SB_RUNTIME=${SB_RUNTIME:-/tmp/singbox-runtime}' "${script}" >/dev/null || fail "runtime/staging separation"
grep -F 'SB_RUNTIME="/tmp/singbox-runtime"' "${project}/plugin/singbox/scripts/singbox_base.sh" >/dev/null || fail "shared runtime/staging separation"
grep -F 'set_default sbx_sub_url_1' "${install_script}" >/dev/null || fail "private subscription DBus prefix"
if grep -E 'set_default singbox_sub_url_[12][[:space:]]' "${install_script}" >/dev/null 2>&1; then
    fail "subscription bearer URL would be exposed by /_api/singbox_"
fi
grep -F 'MANAGE_LOCK="/tmp/singbox-runtime/action.lock"' "${install_script}" >/dev/null || fail "installer action lock"
grep -F 'ACTION_LOCK="${RUNTIME}/action.lock"' "${uninstall_script}" >/dev/null || fail "uninstaller action lock"
grep -F '[ "${MANAGE_OWNER}" = "$$" ]' "${install_script}" >/dev/null || fail "installer owner-only lock release"
grep -F '[ "${ACTION_OWNER}" = "$$" ]' "${uninstall_script}" >/dev/null || fail "uninstaller owner-only lock release"
install_lock_line=$(grep -nF 'acquire_manage_lock ||' "${install_script}" | sed -n '1s/:.*//p')
install_cru_line=$(grep -nF '"${CRU}" d singbox_update' "${install_script}" | sed -n '1s/:.*//p')
[ "${install_lock_line}" -lt "${install_cru_line}" ] || fail "installer must own action lock before deleting cron"
uninstall_lock_line=$(grep -nF 'acquire_action_lock ||' "${uninstall_script}" | sed -n '1s/:.*//p')
uninstall_cru_line=$(grep -nF '"${CRU}" d singbox_update' "${uninstall_script}" | sed -n '1s/:.*//p')
[ "${uninstall_lock_line}" -lt "${uninstall_cru_line}" ] || fail "uninstaller must own action lock before deleting cron"
grep -F 'restore_previous_schedule' "${install_script}" >/dev/null || fail "installer failure must restore prior schedule"
grep -F 'restore_previous_schedule' "${uninstall_script}" >/dev/null || fail "uninstaller abort must restore prior schedule"
install_suspend_line=$(grep -nF '    ENABLE_SUSPENDED=1' "${install_script}" | sed -n '1s/:.*//p')
install_disable_line=$(awk -v start="${install_suspend_line}" 'NR > start && index($0, "    dbus set singbox_enable=0") { print NR; exit }' "${install_script}")
[ "${install_suspend_line}" -lt "${install_disable_line}" ] || fail "installer signal guard must precede enable mutation"
uninstall_quiesce_line=$(grep -nF '    UNINSTALL_QUIESCED=1' "${uninstall_script}" | sed -n '1s/:.*//p')
uninstall_disable_line=$(grep -nF '    "${KSROOT}/bin/dbus" set singbox_enable=0' "${uninstall_script}" | sed -n '1s/:.*//p')
[ "${uninstall_quiesce_line}" -lt "${uninstall_disable_line}" ] || fail "uninstaller signal guard must precede enable mutation"
for target_token in RT-AX86U_PRO aarch64 3.0.0.6 102.7 4.19.183
do
    grep -F "${target_token}" "${script}" >/dev/null || fail "runtime target lock missing ${target_token}"
done
grep -F '\"mode\":' "${project}/plugin/singbox/scripts/singbox_status.sh" >/dev/null || fail "status API mode field"
grep -F '\"health\":' "${project}/plugin/singbox/scripts/singbox_status.sh" >/dev/null || fail "status API health field"
grep -F 'health === "direct-bypass"' "${project}/plugin/singbox/webs/Module_singbox.asp" >/dev/null || fail "WebUI direct-bypass health branch"
grep -F '直连旁路（核心和规则未运行）' "${project}/plugin/singbox/webs/Module_singbox.asp" >/dev/null || fail "WebUI direct-bypass label"
grep -F 'singbox_runtime_status="direct-bypass"' "${project}/plugin/singbox/scripts/singbox_config.sh" >/dev/null || fail "apply direct-bypass status"
grep -F 'singbox_runtime_status="direct-bypass"' "${project}/plugin/singbox/scripts/singbox_subscribe.sh" >/dev/null || fail "subscription direct-bypass status"
grep -F 'sb_pick_exec "${KSROOT}/bin/curl"' "${project}/plugin/singbox/scripts/singbox_subscribe.sh" >/dev/null || fail "Koolshare curl must be first subscription candidate"
grep -F 'sb_pick_exec "${KSROOT}/bin/wget"' "${project}/plugin/singbox/scripts/singbox_subscribe.sh" >/dev/null || fail "Koolshare wget must be first subscription candidate"
grep -F -- '--proto-redir "${sb_redirect_proto}"' "${project}/plugin/singbox/scripts/singbox_subscribe.sh" >/dev/null || fail "subscription redirect protocol must follow initial scheme"
grep -F "https://*) sb_redirect_proto='=https'" "${project}/plugin/singbox/scripts/singbox_subscribe.sh" >/dev/null || fail "HTTPS redirect downgrade protection"
grep -F 'umask 077' "${project}/plugin/singbox/scripts/singbox_hook.sh" >/dev/null || fail "hook restrictive umask"
grep -F 'chmod 600 "${sb_log_path}"' "${project}/plugin/singbox/scripts/singbox_base.sh" >/dev/null || fail "management log permission hardening"
grep -F 'run_serialized_async' "${project}/plugin/singbox/scripts/singbox_hook.sh" >/dev/null || fail "network hooks must serialize on action lock"
if grep -F '跳过 ${SERVICE_ACTION}' "${project}/plugin/singbox/scripts/singbox_hook.sh" >/dev/null 2>&1; then
    fail "network hook must not discard a pending event while action lock is held"
fi
grep -F 'stop rollback-apply' "${project}/plugin/singbox/scripts/singbox_config.sh" >/dev/null || fail "config rollback must stop before restoring disk"
grep -F 'stop rollback-subscription' "${project}/plugin/singbox/scripts/singbox_subscribe.sh" >/dev/null || fail "subscription rollback must stop before restoring disk"
grep -F 'stop upgrade-start-failed' "${install_script}" >/dev/null || fail "upgrade start failure must attempt safe stop"
grep -F 'upgrade-error-attached' "${install_script}" >/dev/null || fail "upgrade stop failure must not claim direct"
grep -F 'safe_prepare_log_file "${SB_CORE_LOG}"' "${script}" >/dev/null || fail "core log symlink guard"
grep -F 'sb_prepare_log_file "${SB_LOG_FILE}"' "${project}/plugin/singbox/scripts/singbox_base.sh" >/dev/null || fail "management log symlink guard"
pass "static network and staging safety boundaries"

reset_fixture
export MOCK_DBUS_ENABLE=0
sh "${script}" start >/dev/null || fail "disabled start"
assert_empty "${tmp}/state/iptables.rules"
assert_empty "${tmp}/state/events.log"
pass "disabled start is passive"

reset_fixture
printf '%s\n' 'management-sentinel' > "${tmp}/management-target"
if ln -s "${tmp}/management-target" "${tmp}/runtime/singbox.log" 2>/dev/null && [ -L "${tmp}/runtime/singbox.log" ]; then
    if sh "${script}" start >/dev/null 2>&1; then
        fail "service accepted a symlink management log"
    fi
    [ "$(sed -n '1p' "${tmp}/management-target")" = management-sentinel ] || fail "management log symlink target was modified"
    assert_empty "${tmp}/state/iptables.rules"
    assert_empty "${tmp}/state/events.log"
    pass "management log symlink is rejected without touching its target"
else
    rm -f "${tmp}/runtime/singbox.log"
    pass "management log symlink test skipped on filesystem without symlinks"
fi

reset_fixture
printf '%s\n' 'core-sentinel' > "${tmp}/core-target"
if ln -s "${tmp}/core-target" "${SB_CORE_LOG}" 2>/dev/null && [ -L "${SB_CORE_LOG}" ]; then
    if sh "${script}" start >/dev/null 2>&1; then
        fail "service accepted a symlink core log"
    fi
    [ "$(sed -n '1p' "${tmp}/core-target")" = core-sentinel ] || fail "core log symlink target was modified"
    assert_empty "${tmp}/state/iptables.rules"
    assert_empty "${tmp}/state/events.log"
    pass "core log symlink is rejected before core or network attach"
else
    rm -f "${SB_CORE_LOG}"
    pass "core log symlink test skipped on filesystem without symlinks"
fi

reset_fixture
export MOCK_UNAME_RELEASE=9.9.9-unverified
if sh "${script}" start >/dev/null 2>&1; then
    fail "unverified runtime unexpectedly accepted proxy interception"
fi
assert_empty "${tmp}/state/iptables.rules"
assert_empty "${tmp}/state/events.log"
pass "runtime target drift fails open before core or network attach"

reset_fixture
export MOCK_DBUS_MODE=direct
export MOCK_UNAME_RELEASE=9.9.9-unverified
export SB_BIN=${tmp}/missing-core
export SB_CONFIG=${tmp}/missing-config.json
rm -f "${tmp}/root/configs/singbox/config.json" "${tmp}/runtime/node_ipv4.txt"
sh "${script}" start >/dev/null || fail "empty direct bypass start"
assert_empty "${tmp}/state/iptables.rules"
assert_empty "${tmp}/state/events.log"
[ ! -e "${tmp}/runtime/sing-box.pid" ] || fail "direct bypass started a core"
[ ! -e "${tmp}/runtime/watchdog.pid" ] || fail "direct bypass started a watchdog"
direct_status=$(sh "${script}" status)
printf '%s\n' "${direct_status}" | grep '^mode=direct$' >/dev/null 2>&1 || fail "direct status mode"
printf '%s\n' "${direct_status}" | grep '^health=direct-bypass$' >/dev/null 2>&1 || fail "direct status health"
printf '%s\n' "${direct_status}" | grep '^core=stopped$' >/dev/null 2>&1 || fail "direct status core"
printf '%s\n' "${direct_status}" | grep '^network=direct$' >/dev/null 2>&1 || fail "direct status network"
pass "direct mode is healthy bypass without target, nodes, config or core"

reset_fixture
sh "${script}" start >/dev/null || fail "proxy-to-direct setup"
export MOCK_DBUS_MODE=direct
sh "${script}" start >/dev/null || fail "proxy-to-direct transition"
assert_empty "${tmp}/state/iptables.rules"
[ ! -e "${tmp}/runtime/sing-box.pid" ] || fail "proxy-to-direct retained core"
[ ! -e "${tmp}/runtime/watchdog.pid" ] || fail "proxy-to-direct retained watchdog"
assert_contains "${tmp}/state/events.log" 'core-start'
pass "switching to direct detaches rules before stopping the core"

reset_fixture
mkdir "${tmp}/runtime/control.lock" || fail "prepare lock init window"
/usr/bin/sleep 5 &
lock_owner=$!
(
    sleep 0.2
    printf '%s\n' "${lock_owner}" > "${tmp}/runtime/control.lock/pid"
) &
lock_writer=$!
if sh "${script}" start >/dev/null 2>&1; then
    fail "controller stole a lock during its PID initialization window"
fi
wait "${lock_writer}" || fail "lock owner writer"
[ -d "${tmp}/runtime/control.lock" ] || fail "live initializing lock was removed"
[ "$(sed -n '1p' "${tmp}/runtime/control.lock/pid")" = "${lock_owner}" ] || fail "initializing lock owner changed"
kill "${lock_owner}" 2>/dev/null || true
rm -f "${tmp}/runtime/control.lock/pid"
rmdir "${tmp}/runtime/control.lock"
pass "lock initialization window cannot be reclaimed from a live owner"

reset_fixture
export MOCK_CONFIG_FAIL=1
if sh "${script}" start >/dev/null 2>&1; then
    fail "invalid configuration unexpectedly started"
fi
unset MOCK_CONFIG_FAIL
if grep -R 'sensitive-node-password-for-test' "${tmp}" >/dev/null 2>&1; then
    fail "core check diagnostics leaked into a log"
fi
assert_empty "${tmp}/state/iptables.rules"
pass "configuration diagnostics cannot leak node secrets"

reset_fixture
sh "${script}" start >/dev/null || fail "TCP-only start"
first_event=$(sed -n '1p' "${tmp}/state/events.log")
[ "${first_event}" = core-start ] || fail "core was not started before attach"
case "$(uname -s 2>/dev/null)" in
    MINGW*|MSYS*|CYGWIN*) ;;
    *)
        [ "$(stat -c '%a' "${tmp}/runtime/singbox.log")" = 600 ] || fail "service log is not mode 600"
        [ "$(stat -c '%a' "${SB_CORE_LOG}")" = 600 ] || fail "core log is not mode 600"
        ;;
esac
assert_contains "${tmp}/state/iptables.rules" 'nat|PREROUTING|-i br0 -p tcp -j SINGBOX_TCP'
assert_contains "${tmp}/state/iptables.rules" 'nat|SINGBOX_TCP|-p tcp -m addrtype --dst-type LOCAL -j RETURN'
assert_contains "${tmp}/state/iptables.rules" 'nat|SINGBOX_TCP|-p tcp --dport 53 -j RETURN'
tcp_local_line=$(grep -nF 'nat|SINGBOX_TCP|-p tcp -m addrtype --dst-type LOCAL -j RETURN' "${tmp}/state/iptables.rules" | sed -n '1s/:.*//p')
tcp_dns_line=$(grep -nF 'nat|SINGBOX_TCP|-p tcp --dport 53 -j RETURN' "${tmp}/state/iptables.rules" | sed -n '1s/:.*//p')
tcp_redirect_line=$(grep -nF 'nat|SINGBOX_TCP|-p tcp -j REDIRECT --to-ports 12345' "${tmp}/state/iptables.rules" | sed -n '1s/:.*//p')
[ "${tcp_local_line}" -lt "${tcp_dns_line}" ] && [ "${tcp_dns_line}" -lt "${tcp_redirect_line}" ] || fail "DNS bypass is not before TCP REDIRECT"
if grep -F 'mangle|PREROUTING' "${tmp}/state/iptables.rules" >/dev/null 2>&1; then
    fail "fresh TCP-only path unexpectedly attached UDP"
fi
sh "${script}" stop >/dev/null || fail "TCP-only stop"
assert_empty "${tmp}/state/iptables.rules"
sh "${script}" verify-clean >/dev/null || fail "clean verification after stop"
pass "core-first TCP REDIRECT and exact stop cleanup"

reset_fixture
sh "${script}" start >/dev/null || fail "firewall reset setup"
: > "${tmp}/state/iptables.rules"
: > "${tmp}/state/iptables.chains"
sh "${script}" reload-net >/dev/null || fail "firewall reset reload"
assert_contains "${tmp}/state/iptables.rules" 'nat|PREROUTING|-i br0 -p tcp -j SINGBOX_TCP'
sh "${script}" stop >/dev/null || fail "firewall reset cleanup"
pass "firewall reset rebuild keeps monitor-before-attach ordering"

reset_fixture
sh "${script}" start >/dev/null || fail "mixed-state recovery setup"
core_pid=$(sed -n '1p' "${tmp}/runtime/sing-box.pid")
printf '%s\n' rollback-error > "${tmp}/state/dbus.runtime_status"
if sh "${script}" reload-net >/dev/null 2>&1; then
    fail "mixed-state firewall event unexpectedly reattached interception"
fi
assert_empty "${tmp}/state/iptables.rules"
kill -0 "${core_pid}" 2>/dev/null || fail "mixed-state guard killed the retained core"
recovery_status=$(sh "${script}" status)
printf '%s\n' "${recovery_status}" | grep '^network=direct$' >/dev/null 2>&1 || fail "mixed-state guard did not remain direct"
printf '%s\n' "${recovery_status}" | grep '^health=recovery-required$' >/dev/null 2>&1 || fail "mixed-state status is not recovery-required"
sh "${script}" stop >/dev/null || fail "mixed-state recovery cleanup"
pass "mixed-state recovery blocks automatic rule reattach and stays direct"

reset_fixture
export MOCK_DBUS_UDP=1
sh "${script}" start >/dev/null || fail "UDP opt-in start"
assert_contains "${tmp}/state/iptables.rules" 'mangle|PREROUTING|-i br0 -p udp -j SINGBOX_UDP'
assert_contains "${tmp}/state/iptables.rules" 'mangle|SINGBOX_UDP|-p udp -m addrtype --dst-type LOCAL -j RETURN'
assert_contains "${tmp}/state/iptables.rules" 'mangle|SINGBOX_UDP|-p udp --dport 53 -j RETURN'
udp_local_line=$(grep -nF 'mangle|SINGBOX_UDP|-p udp -m addrtype --dst-type LOCAL -j RETURN' "${tmp}/state/iptables.rules" | sed -n '1s/:.*//p')
udp_dns_line=$(grep -nF 'mangle|SINGBOX_UDP|-p udp --dport 53 -j RETURN' "${tmp}/state/iptables.rules" | sed -n '1s/:.*//p')
udp_tproxy_line=$(grep -nF 'mangle|SINGBOX_UDP|-p udp -j TPROXY --on-port 12346' "${tmp}/state/iptables.rules" | sed -n '1s/:.*//p')
[ "${udp_local_line}" -lt "${udp_dns_line}" ] && [ "${udp_dns_line}" -lt "${udp_tproxy_line}" ] || fail "DNS bypass is not before UDP TPROXY"
[ -s "${tmp}/state/ip.rule" ] || fail "UDP policy rule missing"
[ -s "${tmp}/state/ip.route" ] || fail "UDP policy route missing"
sh "${script}" stop >/dev/null || fail "UDP stop"
assert_empty "${tmp}/state/ip.rule"
assert_empty "${tmp}/state/ip.route"
pass "explicit UDP TPROXY opt-in and owned policy cleanup"

reset_fixture
export MOCK_DBUS_UDP=1
: > "${tmp}/state/targets"
sh "${script}" start >/dev/null || fail "UDP capability fallback start"
assert_contains "${tmp}/state/iptables.rules" 'nat|PREROUTING|-i br0 -p tcp -j SINGBOX_TCP'
if grep -F 'mangle|PREROUTING' "${tmp}/state/iptables.rules" >/dev/null 2>&1; then
    fail "UDP rules attached without a registered TPROXY target"
fi
assert_empty "${tmp}/state/ip.rule"
assert_empty "${tmp}/state/ip.route"
sh "${script}" stop >/dev/null || fail "UDP capability fallback stop"
pass "missing TPROXY capability degrades to TCP-only direct UDP"

reset_fixture
sh "${script}" start >/dev/null || fail "detach-failure setup"
core_pid=$(sed -n '1p' "${tmp}/runtime/sing-box.pid")
printf ' -t nat -D PREROUTING \n' > "${tmp}/state/fail.pattern"
: > "${tmp}/state/fail.always"
if sh "${script}" stop >/dev/null 2>&1; then
    fail "stop succeeded despite PREROUTING detach failure"
fi
kill -0 "${core_pid}" 2>/dev/null || fail "core was killed while owned jump remained"
assert_contains "${tmp}/state/iptables.rules" 'nat|PREROUTING|-i br0 -p tcp -j SINGBOX_TCP'
rm -f "${tmp}/state/fail.pattern" "${tmp}/state/fail.always"
sh "${script}" stop >/dev/null || fail "detach cleanup retry"
pass "detach failure keeps core alive"

reset_fixture
sh "${script}" start >/dev/null || fail "probe-failure setup"
core_pid=$(sed -n '1p' "${tmp}/runtime/sing-box.pid")
printf ' -t nat -nL SINGBOX_TCP \n' > "${tmp}/state/fail.pattern"
printf '2\n' > "${tmp}/state/fail.rc"
: > "${tmp}/state/fail.always"
if sh "${script}" stop >/dev/null 2>&1; then
    fail "stop treated an operational chain probe error as chain absence"
fi
kill -0 "${core_pid}" 2>/dev/null || fail "core was killed after ambiguous chain probe"
rm -f "${tmp}/state/fail.pattern" "${tmp}/state/fail.rc" "${tmp}/state/fail.always"
sh "${script}" stop >/dev/null || fail "probe-failure cleanup retry"
pass "ambiguous iptables reads keep the core alive"

reset_fixture
sh "${script}" start >/dev/null || fail "watchdog retry setup"
core_pid=$(sed -n '1p' "${tmp}/runtime/sing-box.pid")
printf ' -t nat -D PREROUTING \n' > "${tmp}/state/fail.pattern"
printf '5\n' > "${tmp}/state/fail.remaining"
kill -9 "${core_pid}" 2>/dev/null || fail "kill test core"
waited=0
while { [ -s "${tmp}/state/iptables.rules" ] || [ -e "${tmp}/runtime/net.owner" ]; } && [ "${waited}" -lt 20 ]
do
    sleep 1
    waited=$((waited + 1))
done
assert_empty "${tmp}/state/iptables.rules"
[ ! -e "${tmp}/runtime/net.owner" ] || fail "watchdog retained network owner after retries"
[ "$(sed -n '1p' "${tmp}/state/fail.remaining" 2>/dev/null)" = 0 ] || fail "failure injection was not exhausted"
assert_contains "${tmp}/state/dbus.runtime_status" 'crashed-direct'
assert_contains "${tmp}/state/dbus.last_error" '核心异常退出且已恢复直连'
crash_status=$(sh "${script}" status)
printf '%s\n' "${crash_status}" | grep '^health=fail-open$' >/dev/null 2>&1 || fail "crash status is not fail-open"
pass "watchdog retries transient detach failures until direct"

reset_fixture
export SB_CORE_LOG_CHECK_TICKS=1
export SB_CORE_LOG_MAX_BYTES=100
export SB_CORE_LOG_KEEP_BYTES=50
dd if=/dev/zero of="${SB_CORE_LOG}" bs=200 count=1 >/dev/null 2>&1 || fail "prepare core log"
sh "${script}" start >/dev/null || fail "log rotation setup"
sleep 2
core_log_size=$(wc -c < "${SB_CORE_LOG}")
case "${core_log_size}" in ''|*[!0-9]*) fail "invalid rotated log size" ;; esac
[ "${core_log_size}" -le 100 ] || fail "core log was not capped"
sh "${script}" stop >/dev/null || fail "log rotation cleanup"
pass "watchdog caps the core log without touching network state"

reset_fixture
/usr/bin/sleep 20 &
unrelated_pid=$!
printf '%s\n' "${unrelated_pid}" > "${tmp}/runtime/sing-box.pid"
sh "${script}" stop >/dev/null || fail "stop with unrelated PID"
kill -0 "${unrelated_pid}" 2>/dev/null || fail "unrelated process was killed"
kill "${unrelated_pid}" 2>/dev/null || true
pass "full executable-path PID verification prevents wrong-process kill"

reset_fixture
sh "${script}" start >/dev/null || fail "unmount filter setup"
core_pid=$(sed -n '1p' "${tmp}/runtime/sing-box.pid")
sh "${script}" unmount /tmp/mnt/other >/dev/null || fail "unrelated unmount"
kill -0 "${core_pid}" 2>/dev/null || fail "unrelated unmount stopped core"
sh "${script}" unmount /tmp/mnt/l >/dev/null || fail "JFFS-backing unmount"
assert_empty "${tmp}/state/iptables.rules"
sh "${script}" verify-clean >/dev/null || fail "unmount clean verification"
pass "unmount hook only stops for the JFFS backing device"

printf 'All lifecycle safety tests passed.\n'
