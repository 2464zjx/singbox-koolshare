#!/bin/sh

HOOK="/koolshare/scripts/singbox_hook.sh"
[ -x "${HOOK}" ] || exit 0

"${HOOK}" nat-start "$1"
exit 0
