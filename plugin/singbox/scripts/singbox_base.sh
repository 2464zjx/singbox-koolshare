#!/bin/sh

# Shared constants and small POSIX helpers. This file never changes network
# state and deliberately avoids `command -v`, which is missing on the target.

KSROOT="/koolshare"
SB_DATA="${KSROOT}/singbox"
SB_CONFIG_DIR="${KSROOT}/configs/singbox"
# /tmp/singbox is Koolshare's offline-package extraction directory. Runtime
# locks and ownership markers must survive install-script staging cleanup.
SB_RUNTIME="/tmp/singbox-runtime"
SB_UPLOAD="/tmp/upload"
SB_LOG_FILE="${SB_UPLOAD}/singbox_log.txt"
SB_CORE_LOG="${SB_UPLOAD}/singbox_core.log"
SB_NODES_FILE="${SB_CONFIG_DIR}/nodes.json"
SB_CONFIG_FILE="${SB_CONFIG_DIR}/config.json"
SB_CORE="${KSROOT}/bin/sing-box"
SB_HELPER="${KSROOT}/bin/singbox-sub"
SB_SERVICE="${KSROOT}/scripts/singbox_service.sh"
SB_GENERATE="${KSROOT}/scripts/singbox_generate.sh"
SB_SUBSCRIBE="${KSROOT}/scripts/singbox_subscribe.sh"

PATH="${KSROOT}/bin:/sbin:/bin:/usr/sbin:/usr/bin:${PATH:-}"
export PATH
umask 077

if [ -f "${KSROOT}/scripts/base.sh" ]; then
    . "${KSROOT}/scripts/base.sh"
fi

sb_prepare_log_file() {
    sb_log_path=$1
    [ ! -L "${sb_log_path}" ] || return 1
    if [ -e "${sb_log_path}" ]; then
        [ -f "${sb_log_path}" ] || return 1
    else
        (umask 077; : > "${sb_log_path}") || return 1
    fi
    [ ! -L "${sb_log_path}" ] && [ -f "${sb_log_path}" ] || return 1
    chmod 600 "${sb_log_path}" 2>/dev/null || return 1
}

sb_ensure_dirs() {
    mkdir -p "${SB_CONFIG_DIR}" "${SB_RUNTIME}" "${SB_UPLOAD}" || return 1
    chmod 700 "${SB_CONFIG_DIR}" "${SB_RUNTIME}" 2>/dev/null
    sb_prepare_log_file "${SB_LOG_FILE}" || return 1
}

sb_log() {
    sb_ensure_dirs >/dev/null 2>&1 || return 1
    printf '%s [singbox] %s\n' "$(TZ=UTC-8 date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" "$*" >> "${SB_LOG_FILE}"
}

sb_dbus_get() {
    sb_dbus_value=$(dbus get "$1" 2>/dev/null)
    [ "${sb_dbus_value}" = null ] && sb_dbus_value=
    printf '%s\n' "${sb_dbus_value}"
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
    sb_applied_mode=$(sb_dbus_get singbox_applied_mode)
    sb_applied_selected=$(sb_dbus_get singbox_applied_selected)
    sb_applied_udp=$(sb_dbus_get singbox_applied_udp_enable)
    sb_applied_log=$(sb_dbus_get singbox_applied_log_level)
    [ -n "${sb_applied_mode}" ] || sb_applied_mode=$(sb_dbus_get singbox_mode)
    [ -n "${sb_applied_selected}" ] || sb_applied_selected=$(sb_dbus_get singbox_selected)
    [ -n "${sb_applied_udp}" ] || sb_applied_udp=$(sb_dbus_get singbox_udp_enable)
    [ -n "${sb_applied_log}" ] || sb_applied_log=$(sb_dbus_get singbox_log_level)
    sb_normalize_settings "${sb_applied_mode}" "${sb_applied_selected}" "${sb_applied_udp}" "${sb_applied_log}"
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

sb_restore_public_from_applied() {
    sb_snapshot_applied_settings
    sb_publish_public_settings "${SB_SNAPSHOT_MODE}" "${SB_SNAPSHOT_SELECTED}" "${SB_SNAPSHOT_UDP}" "${SB_SNAPSHOT_LOG_LEVEL}"
}

sb_pick_exec() {
    for sb_pick_path in "$@"
    do
        if [ -x "${sb_pick_path}" ]; then
            printf '%s\n' "${sb_pick_path}"
            return 0
        fi
    done
    return 1
}

sb_is_uint() {
    case "$1" in
        ''|*[!0-9]*) return 1 ;;
        *) return 0 ;;
    esac
}

sb_bool() {
    [ "$1" = 1 ]
}

sb_lock_acquire() {
    sb_lock_path=$1
    sb_ensure_dirs || return 1
    if mkdir "${sb_lock_path}" 2>/dev/null; then
        printf '%s\n' "$$" > "${sb_lock_path}/pid" || {
            rm -f "${sb_lock_path}/pid" 2>/dev/null
            rmdir "${sb_lock_path}" 2>/dev/null
            return 1
        }
        return 0
    fi
    sb_lock_pid=$(sed -n '1p' "${sb_lock_path}/pid" 2>/dev/null)
    if ! sb_is_uint "${sb_lock_pid}"; then
        # mkdir and the PID write cannot be one filesystem operation. Do not
        # steal a lock from a process that is still in that short init window.
        sleep 1
        sb_lock_pid=$(sed -n '1p' "${sb_lock_path}/pid" 2>/dev/null)
    fi
    if sb_is_uint "${sb_lock_pid}" && kill -0 "${sb_lock_pid}" 2>/dev/null; then
        return 1
    fi
    rm -f "${sb_lock_path}/pid" 2>/dev/null
    rmdir "${sb_lock_path}" 2>/dev/null || return 1
    mkdir "${sb_lock_path}" 2>/dev/null || return 1
    printf '%s\n' "$$" > "${sb_lock_path}/pid" || {
        rm -f "${sb_lock_path}/pid" 2>/dev/null
        rmdir "${sb_lock_path}" 2>/dev/null
        return 1
    }
}

sb_lock_release() {
    sb_lock_path=$1
    sb_lock_pid=$(sed -n '1p' "${sb_lock_path}/pid" 2>/dev/null)
    if [ "${sb_lock_pid}" = "$$" ]; then
        rm -f "${sb_lock_path}/pid" 2>/dev/null
        rmdir "${sb_lock_path}" 2>/dev/null
    fi
}

sb_atomic_copy() {
    sb_atomic_source=$1
    sb_atomic_target=$2
    sb_atomic_mode=$3
    sb_atomic_temp="${sb_atomic_target}.new.$$"
    cp -f "${sb_atomic_source}" "${sb_atomic_temp}" || return 1
    chmod "${sb_atomic_mode}" "${sb_atomic_temp}" 2>/dev/null || {
        rm -f "${sb_atomic_temp}" 2>/dev/null
        return 1
    }
    mv -f "${sb_atomic_temp}" "${sb_atomic_target}" || {
        rm -f "${sb_atomic_temp}" 2>/dev/null
        return 1
    }
}

sb_sync_schedule() {
    sb_cru=$(sb_pick_exec /usr/sbin/cru /sbin/cru /usr/bin/cru /bin/cru 2>/dev/null)
    [ -x "${sb_cru}" ] || return 0
    "${sb_cru}" d singbox_update >/dev/null 2>&1
    [ "$(sb_dbus_get singbox_auto_update)" = 1 ] || return 0
    sb_update_hour=$(sb_dbus_get singbox_update_hour)
    if ! sb_is_uint "${sb_update_hour}" || [ "${sb_update_hour}" -gt 23 ] 2>/dev/null; then
        sb_update_hour=4
        dbus set singbox_update_hour=4
    fi
    "${sb_cru}" a singbox_update "0 ${sb_update_hour} * * * ${SB_SUBSCRIBE} cron" >/dev/null 2>&1
}

sb_finish_marker() {
    sb_prepare_log_file "${SB_LOG_FILE}" || return 1
    printf '%s\n' 'XU6J03M6' >> "${SB_LOG_FILE}"
}
