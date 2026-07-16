#!/bin/sh

umask 077

KSROOT="/koolshare"
SERVICE="${KSROOT}/scripts/singbox_service.sh"
PLUGIN_BASE="${KSROOT}/scripts/singbox_base.sh"
LOG_FILE="/tmp/upload/singbox_log.txt"
ACTION="$1"
EVENT_ARG="$2"
HOOK_RC=0

[ -f "${KSROOT}/scripts/base.sh" ] || exit 0
. "${KSROOT}/scripts/base.sh"

mkdir -p /tmp/upload
[ ! -L "${LOG_FILE}" ] || exit 1
if [ -e "${LOG_FILE}" ]; then
	[ -f "${LOG_FILE}" ] || exit 1
else
	: > "${LOG_FILE}" || exit 1
fi
[ ! -L "${LOG_FILE}" ] && [ -f "${LOG_FILE}" ] || exit 1
chmod 600 "${LOG_FILE}" 2>/dev/null || exit 1

log_hook() {
	echo "[$(TZ=UTC-8 date '+%Y-%m-%d %H:%M:%S')] [hook] $*" >>"${LOG_FILE}"
}

run_serialized_async() {
	SERVICE_ACTION="$1"
	SERVICE_REASON="$2"
	(
		if [ ! -r "${PLUGIN_BASE}" ]; then
			log_hook "忽略 ${SERVICE_ACTION}：管理锁后端缺失。"
			exit 0
		fi
		. "${PLUGIN_BASE}"
		HOOK_ACTION_LOCK="${SB_RUNTIME}/action.lock"
		HOOK_LOCK_WAIT_TICKS=0
		while ! sb_lock_acquire "${HOOK_ACTION_LOCK}"
		do
			HOOK_LOCK_WAIT_TICKS=$((HOOK_LOCK_WAIT_TICKS + 1))
			if [ "${HOOK_LOCK_WAIT_TICKS}" -ge 60 ]; then
				log_hook "${SERVICE_ACTION} 仍在等待管理事务完成；网络事件不会丢弃。"
				HOOK_LOCK_WAIT_TICKS=0
			fi
			sleep 1
		done
		trap 'sb_lock_release "${HOOK_ACTION_LOCK}"' 0
		trap 'exit 1' 1 2 15
		"${SERVICE}" "${SERVICE_ACTION}" "${SERVICE_REASON}"
		HOOK_SERVICE_RC=$?
		trap - 0 1 2 15
		sb_lock_release "${HOOK_ACTION_LOCK}"
		exit "${HOOK_SERVICE_RC}"
	) >>"${LOG_FILE}" 2>&1 &
}

ENABLED="$(dbus get singbox_enable 2>/dev/null)"

case "${ACTION}" in
	stop)
		# Stop events are honored even if dbus says disabled; this makes cleanup
		# idempotent after an interrupted apply operation.
		if [ -x "${SERVICE}" ]; then
			"${SERVICE}" stop "${EVENT_ARG:-hook-stop}" >>"${LOG_FILE}" 2>&1 || HOOK_RC=$?
		fi
		;;
	restart)
		[ "${ENABLED}" = "1" ] || exit 0
		[ -x "${SERVICE}" ] || exit 0
		run_serialized_async restart "${EVENT_ARG:-hook-restart}"
		;;
	wan-start|nat-start|mount)
		[ "${ENABLED}" = "1" ] || exit 0
		if [ ! -x "${SERVICE}" ]; then
			log_hook "忽略 ${ACTION}：服务后端尚未安装。"
			exit 0
		fi
		run_serialized_async "${ACTION}" "${EVENT_ARG}"
		;;
	unmount)
		# Always let the backend inspect an unmount event. It must stop only when
		# the affected device backs /jffs or its own data directory.
		if [ -x "${SERVICE}" ]; then
			"${SERVICE}" unmount "${EVENT_ARG}" >>"${LOG_FILE}" 2>&1 || HOOK_RC=$?
		fi
		;;
	*)
		log_hook "忽略未知事件：${ACTION}"
		;;
esac

exit "${HOOK_RC}"
