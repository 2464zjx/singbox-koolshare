#!/bin/sh
set -eu

base=$(CDPATH= cd "$(dirname "$0")" && pwd)
source_hook=${base}/../plugin/singbox/scripts/singbox_hook.sh
tmp=${TMPDIR:-/tmp}/singbox-hook-test.$$
holder_pid=

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

cleanup() {
    case "${holder_pid}" in ''|*[!0-9]*) ;; *) kill "${holder_pid}" 2>/dev/null || true ;; esac
    rm -rf "${tmp}"
}
trap cleanup 0 1 2 15

mkdir -p "${tmp}/root/scripts" "${tmp}/mockbin" "${tmp}/runtime"
export TEST_ROOT=${tmp}/root
export TEST_RUNTIME=${tmp}/runtime
export TEST_SERVICE_LOG=${tmp}/service.log
export PATH=${tmp}/mockbin:/usr/bin:/bin

cat > "${tmp}/root/scripts/base.sh" <<'EOF'
# minimal softcenter base fixture
EOF
cat > "${tmp}/root/scripts/singbox_base.sh" <<'EOF'
SB_RUNTIME=${TEST_RUNTIME}
sb_lock_acquire() {
    lock_path=$1
    if mkdir "${lock_path}" 2>/dev/null; then
        printf '%s\n' "$$" > "${lock_path}/pid"
        return 0
    fi
    owner=$(sed -n '1p' "${lock_path}/pid" 2>/dev/null)
    case "${owner}" in ''|*[!0-9]*) return 1 ;; esac
    kill -0 "${owner}" 2>/dev/null && return 1
    rm -f "${lock_path}/pid"
    rmdir "${lock_path}" 2>/dev/null || return 1
    mkdir "${lock_path}" || return 1
    printf '%s\n' "$$" > "${lock_path}/pid"
}
sb_lock_release() {
    [ "$(sed -n '1p' "$1/pid" 2>/dev/null)" = "$$" ] || return 0
    rm -f "$1/pid"
    rmdir "$1"
}
EOF
cat > "${tmp}/root/scripts/singbox_service.sh" <<'EOF'
#!/bin/sh
printf '%s|%s\n' "${1:-}" "${2:-}" >> "${TEST_SERVICE_LOG}"
EOF
cat > "${tmp}/mockbin/dbus" <<'EOF'
#!/bin/sh
[ "${1:-}:${2:-}" = get:singbox_enable ] || exit 1
printf '1\n'
EOF
chmod 755 "${tmp}/root/scripts/singbox_service.sh" "${tmp}/mockbin/dbus"

awk -v root="${tmp}/root" -v log_file="${tmp}/hook.log" '
    /^KSROOT=/ { print "KSROOT=\"" root "\""; next }
    /^LOG_FILE=/ { print "LOG_FILE=\"" log_file "\""; next }
    { print }
' "${source_hook}" > "${tmp}/hook.sh"

mkdir "${tmp}/runtime/action.lock"
/usr/bin/sleep 20 &
holder_pid=$!
printf '%s\n' "${holder_pid}" > "${tmp}/runtime/action.lock/pid"
: > "${TEST_SERVICE_LOG}"
sh "${tmp}/hook.sh" nat-start firewall-event
sleep 6
[ ! -s "${TEST_SERVICE_LOG}" ] || fail "nat hook entered service while action transaction held"
kill "${holder_pid}" 2>/dev/null || true
holder_pid=
rm -f "${tmp}/runtime/action.lock/pid"
rmdir "${tmp}/runtime/action.lock"

waited=0
while [ ! -s "${TEST_SERVICE_LOG}" ] && [ "${waited}" -lt 8 ]; do
    sleep 1
    waited=$((waited + 1))
done
grep -F 'nat-start|firewall-event' "${TEST_SERVICE_LOG}" >/dev/null || fail "nat hook did not run after long action lock release"
printf '%s\n' 'PASS: network rebuild hook survives a lock held beyond the former timeout'

mkdir "${tmp}/runtime/action.lock"
/usr/bin/sleep 20 &
holder_pid=$!
printf '%s\n' "${holder_pid}" > "${tmp}/runtime/action.lock/pid"
: > "${TEST_SERVICE_LOG}"
sh "${tmp}/hook.sh" stop shutdown-event
grep -F 'stop|shutdown-event' "${TEST_SERVICE_LOG}" >/dev/null || fail "stop hook was blocked by action lock"
kill "${holder_pid}" 2>/dev/null || true
holder_pid=
rm -f "${tmp}/runtime/action.lock/pid"
rmdir "${tmp}/runtime/action.lock"
printf '%s\n' 'PASS: stop remains synchronous and bypasses action lock for fail-open cleanup'

printf '%s\n' 'All hook serialization tests passed.'
