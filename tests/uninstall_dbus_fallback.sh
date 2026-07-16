#!/bin/sh

set -u

base=$(CDPATH= cd "$(dirname "$0")" && pwd)
project=$(CDPATH= cd "${base}/.." && pwd)
uninstall=${project}/plugin/singbox/uninstall.sh
tmp=${TMPDIR:-/tmp}/singbox-uninstall-dbus-test.$$

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

cleanup() {
    rm -rf "${tmp}"
}
trap cleanup 0 1 2 15

mkdir -p "${tmp}/root/bin" "${tmp}/root/scripts" "${tmp}/runtime" "${tmp}/mock"
: > "${tmp}/root/scripts/base.sh"
: > "${tmp}/dbus.log"

cat > "${tmp}/mock/dbus" <<'EOF'
#!/bin/sh
printf '%s %s\n' "${1:-}" "${2:-}" >> "${TEST_DBUS_LOG}"
case "${1:-}:${2:-}" in
    get:singbox_enable) printf '%s\n' 1 ;;
    get:singbox_auto_update) printf '%s\n' 0 ;;
    get:singbox_update_hour) printf '%s\n' 4 ;;
    set:*|remove:*) exit 0 ;;
    list:singbox_) exit 0 ;;
    *) exit 1 ;;
esac
EOF

cat > "${tmp}/root/scripts/singbox_service.sh" <<'EOF'
#!/bin/sh
printf '%s\n' "${1:-}" >> "${TEST_SERVICE_LOG}"
exit 1
EOF

chmod 755 "${tmp}/mock/dbus" "${tmp}/root/scripts/singbox_service.sh"
export TEST_DBUS_LOG=${tmp}/dbus.log
export TEST_SERVICE_LOG=${tmp}/service.log

if KSROOT="${tmp}/root" RUNTIME="${tmp}/runtime" DBUS="${tmp}/mock/dbus" \
    sh "${uninstall}" >/dev/null 2>&1; then
    fail "uninstall unexpectedly succeeded after the service refused safe cleanup"
fi

disable_line=$(grep -n '^set singbox_enable=0$' "${tmp}/dbus.log" | sed -n '1s/:.*//p')
restore_line=$(grep -n '^set singbox_enable=1$' "${tmp}/dbus.log" | sed -n '1s/:.*//p')
[ -n "${disable_line}" ] || fail "resolved DBus backend was not used to quiesce"
[ -n "${restore_line}" ] || fail "resolved DBus backend was not used to restore state"
[ "${disable_line}" -lt "${restore_line}" ] || fail "enable state was restored before quiesce"
[ ! -d "${tmp}/runtime/action.lock" ] || fail "failed uninstall retained the action lock"
grep -x stop "${tmp}/service.log" >/dev/null 2>&1 || fail "service stop was not attempted"

printf '%s\n' 'PASS: uninstaller uses the resolved DBus backend for quiesce and rollback'
