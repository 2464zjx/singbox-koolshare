#!/bin/sh

HOOK="/koolshare/scripts/singbox_hook.sh"
[ -x "${HOOK}" ] || exit 0

# Unmount cleanup is synchronous; the caller must not detach /jffs before the
# backend has removed its own firewall rules and policy routes.
exec "${HOOK}" unmount "$1"
