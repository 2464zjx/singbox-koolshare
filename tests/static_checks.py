#!/usr/bin/env python3
"""Project-specific safety assertions for the first RT-AX86U Pro release."""

from __future__ import annotations

from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]
PLUGIN = ROOT / "plugin" / "singbox"
SHELL_FILES = sorted(PLUGIN.rglob("*.sh"))


def fail(message: str) -> None:
    raise SystemExit(message)


def executable_lines(text: str) -> str:
    return "\n".join(
        line for line in text.splitlines() if line.strip() and not line.lstrip().startswith("#")
    )


def main() -> None:
    if not SHELL_FILES:
        fail("no shell files found")

    combined = ""
    for path in SHELL_FILES:
        data = path.read_bytes()
        try:
            text = data.decode("utf-8")
        except UnicodeDecodeError as error:
            fail(f"not valid UTF-8: {path}: {error}")
        if not text.startswith("#!/bin/sh\n") and not text.startswith("#!/bin/sh\r\n"):
            fail(f"shell script must use /bin/sh: {path}")
        active = executable_lines(text)
        forbidden = {
            r"\bcommand\s+-v\b": "target shell has no command builtin",
            r"\beval\b": "eval is forbidden",
            r"\b(?:killall|pkill)\b": "global process killing is forbidden",
            r"\bnvram\s+(?:set|unset|commit)\b": "firmware NVRAM writes are forbidden",
            r"\bip6tables\b": "IPv6 firewall mutation is forbidden",
            r"(?:^|[ \t])(?:-A|-I|-D|-F|-X)[ \t]+OUTPUT\b": "router OUTPUT chain is out of scope",
            r"(?:^|[ \t])(?:-F|-X)[ \t]+(?:PREROUTING|INPUT|FORWARD|OUTPUT|POSTROUTING)\b": "system chain flush/delete is forbidden",
            r"\b(?:modprobe|insmod)[ \t]+[^\n]*\btun(?:\.ko)?\b": "TUN is not used in this release",
            r"/dev/net/tun": "TUN device is out of scope",
        }
        for pattern, reason in forbidden.items():
            if re.search(pattern, active):
                fail(f"{reason}: {path}")
        combined += "\n" + active

    service = (PLUGIN / "scripts" / "singbox_service.sh").read_text("utf-8")
    install = (PLUGIN / "install.sh").read_text("utf-8")
    config = (PLUGIN / "scripts" / "singbox_config.sh").read_text("utf-8")
    base = (PLUGIN / "scripts" / "singbox_base.sh").read_text("utf-8")
    subscribe = (PLUGIN / "scripts" / "singbox_subscribe.sh").read_text("utf-8")
    uninstall = (PLUGIN / "uninstall.sh").read_text("utf-8")
    status = (PLUGIN / "scripts" / "singbox_status.sh").read_text("utf-8")

    required_service_tokens = [
        "SINGBOX_TCP",
        "SINGBOX_UDP",
        "PREROUTING",
        "REDIRECT",
        "TPROXY",
        "net_down",
        "stop_core",
    ]
    for token in required_service_tokens:
        if token not in service:
            fail(f"missing service safety token: {token}")

    if service.index("net_down", service.index("controller_stop()")) > service.index(
        "stop_core", service.index("controller_stop()")
    ):
        fail("controller_stop must detach network rules before stopping the core")

    for token in ["RT-AX86U_PRO", "aarch64", "3.0.0.6", "102.7", "EXTENDNO", "1.9.56"]:
        if token not in install:
            fail(f"installer is not locked to the tested target: {token}")
    for token in ["RT-AX86U_PRO", "aarch64", "3.0.0.6", "102.7", "4.19.183", "verify_tested_target"]:
        if token not in service:
            fail(f"runtime interception is not locked to the tested target: {token}")

    if "singbox_enable=0" not in install:
        fail("fresh install must default to disabled")
    if "singbox_ipv6_proxy=0" not in install:
        fail("installer must record the IPv6-direct invariant")
    for token in [
        "singbox_applied_mode",
        "singbox_applied_selected",
        "singbox_applied_udp_enable",
        "singbox_applied_log_level",
    ]:
        if token not in install:
            fail(f"installer does not initialize applied-setting shadow: {token}")
    for token in [
        "sb_snapshot_public_settings",
        "sb_snapshot_applied_settings",
        "sb_commit_applied_settings",
        "sb_restore_public_from_applied",
    ]:
        if token not in base:
            fail(f"applied-setting transaction helper is missing: {token}")
    if "set_default singbox_sub_url_1" in install or "set_default singbox_sub_url_2" in install:
        fail("actual subscription URLs must not use the public singbox_ API prefix")
    for token in ["sbx_sub_url_1", "sbx_sub_url_2", "singbox_sub_url_1_set", "singbox_sub_url_2_set"]:
        if token not in install:
            fail(f"installer subscription secret migration is incomplete: {token}")
    if "sb_dbus_get sbx_sub_url_1" not in subscribe or "sb_dbus_get sbx_sub_url_2" not in subscribe:
        fail("subscription backend is not using the private DBus prefix")
    if 'sb_pick_exec "${KSROOT}/bin/curl"' not in subscribe or 'sb_pick_exec "${KSROOT}/bin/wget"' not in subscribe:
        fail("subscription downloader does not prefer the Koolshare-provided tools")
    if '--proto-redir "${sb_redirect_proto}"' not in subscribe or "https://*) sb_redirect_proto='=https'" not in subscribe:
        fail("HTTPS subscriptions can be redirected down to plaintext")
    for token in ["ulimit -f 4096", "2097152", '"${#1}" -le 4096', "--max-redirs 5"]:
        if token not in subscribe:
            fail(f"subscription resource boundary is missing: {token}")
    if "HTTPS 订阅需要 curl" not in subscribe:
        fail("wget fallback does not refuse unverifiable HTTPS redirect policy")
    if 'ACTION_LOCK="${SB_RUNTIME}/action.lock"' not in subscribe or "INHERITED_ACTION_LOCK" not in subscribe:
        fail("scheduled subscription updates are not serialized with WebUI actions")
    if "remove sbx_sub_url_1" not in uninstall or "remove sbx_sub_url_2" not in uninstall:
        fail("uninstaller does not remove private subscription URL keys")
    for token in ["DBUS=$(pick_exec", '"${KSROOT}/bin/dbus"', "/usr/bin/dbus", "/bin/dbus"]:
        if token not in uninstall:
            fail(f"uninstaller does not resolve the target firmware DBus fallback: {token}")
    if '"${KSROOT}/bin/dbus" set ' in uninstall or '"${KSROOT}/bin/dbus" get ' in uninstall:
        fail("uninstaller bypasses the resolved DBus backend")
    if '"${DBUS}" set singbox_enable=0' not in uninstall:
        fail("uninstaller does not quiesce through the resolved DBus backend")
    if uninstall.index("[ -x \"${DBUS:-}\" ] || refuse_uninstall") > uninstall.index(
        "acquire_action_lock || refuse_uninstall"
    ):
        fail("uninstaller validates DBus only after changing action state")
    if "INNER_RESPONSE" not in status or "s/\\\\/\\\\\\\\/g; s/\"/\\\\\"/g" not in status:
        fail("status JSON is not escaped for the rogsoft /_resp wrapper")
    if "dnsmasq" in combined or "resolv.conf" in combined:
        fail("firmware DNS mutation is out of scope")
    for protocol, table_chain in [("tcp", "SB_NAT_CHAIN"), ("udp", "SB_MANGLE_CHAIN")]:
        expected = f'-p {protocol} --dport 53 -j RETURN'
        if expected not in service:
            fail(f"{protocol.upper()} DNS is not explicitly kept on its original path")
    if re.search(r"--dport[ \t]+53[^\n]*(?:REDIRECT|TPROXY)", service):
        fail("port 53 must never be redirected or TPROXY intercepted")
    if 'singbox_runtime_status="direct-bypass"' not in config:
        fail("direct apply does not publish the healthy bypass state")
    if 'singbox_runtime_status="direct-bypass"' not in subscribe:
        fail("direct subscription update does not preserve the bypass state")
    for token in [
        "SBX_MODE_OVERRIDE",
        "SBX_SELECTED_OVERRIDE",
        "SBX_UDP_OVERRIDE",
        "SBX_LOG_LEVEL_OVERRIDE",
        "restore_previous_settings",
    ]:
        if token not in config:
            fail(f"configuration transaction setting isolation is incomplete: {token}")
    for token in [
        "recovery_required",
        "transaction_override_present",
        "rollback-error|interrupt-error|upgrade-error-attached",
        "recovery-required",
    ]:
        if token not in service:
            fail(f"mixed-state recovery guard is incomplete: {token}")
    if 'stop rollback-apply' not in config:
        fail("config rollback can restore disk before confirming the core stopped")
    if 'stop rollback-subscription' not in subscribe:
        fail("subscription rollback can restore disk before confirming the core stopped")
    hook = (PLUGIN / "scripts" / "singbox_hook.sh").read_text("utf-8")
    if "run_serialized_async" not in hook or "跳过 ${SERVICE_ACTION}" in hook:
        fail("network hooks can discard an event while the action lock is held")
    if "stop upgrade-start-failed" not in install or "upgrade-error-attached" not in install:
        fail("upgrade start failure can incorrectly claim direct while rules remain")
    if 'safe_prepare_log_file "${SB_CORE_LOG}"' not in service:
        fail("core log path is not checked for symlink/non-regular injection")
    if 'sb_prepare_log_file "${SB_LOG_FILE}"' not in base:
        fail("management log path is not checked for symlink/non-regular injection")
    if '\\"mode\\":' not in status or '\\"health\\":' not in status:
        fail("status API does not expose mode and health")
    if "http_response" not in config or "sb_finish_marker" not in config or "XU6J03M6" not in base:
        fail("Koolshare asynchronous action contract is incomplete")

    print(f"OK: {len(SHELL_FILES)} shell files passed safety assertions")


if __name__ == "__main__":
    main()
