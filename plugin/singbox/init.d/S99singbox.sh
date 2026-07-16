#!/bin/sh

HOOK="/koolshare/scripts/singbox_hook.sh"
[ -x "${HOOK}" ] || exit 0
HOOK_RC=0

case "$1" in
	stop|kill)
		"${HOOK}" stop "wan-$1" || HOOK_RC=$?
		;;
	restart)
		"${HOOK}" restart "wan-restart"
		;;
	*)
		"${HOOK}" wan-start "$1"
		;;
esac

exit "${HOOK_RC}"
