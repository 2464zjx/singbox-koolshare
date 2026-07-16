# Changelog

## 0.1.1 - 2026-07-17

- Fixed the uninstaller's initial DBus backend selection. On the verified
  Merlin 3006.102.7_2 target, DBus is `/usr/bin/dbus` and there is no
  `/koolshare/bin/dbus`.
- Resolve and validate DBus before taking the uninstall action lock, snapshot
  enabled/scheduler state, quiesce through that same backend, and restore the
  previous enabled state if safe cleanup aborts.
- Added a rollback regression test that forces service cleanup to fail and
  verifies DBus disable/restore ordering and action-lock release.
- Bumped the plugin, WebUI, download user-agent and `singbox-sub` component to
  0.1.1.
- Verified the release package on the target RT-AX86U_PRO without installing:
  archive hash and 159 members matched, both ARM64 binaries executed, the
  formal CN rule sets loaded, and an isolated loopback runtime used 22,736 KiB
  RSS without creating firewall or policy-routing state.

### 0.1.0 known issue

Version 0.1.0 used the fallback-aware DBus resolver only during final key
cleanup, while its earlier snapshot, disable and abort-restore steps directly
assumed `/koolshare/bin/dbus`. Normal installation and proxy runtime were not
affected, and a fully successful uninstall could still reach the fallback
cleanup. However, on the verified firmware, an uninstall that aborted while
stopping or verifying network cleanup could not reliably preserve scheduler
state or enforce/restore the intended enabled state. Use 0.1.1 instead; an
existing 0.1.0 installation can be upgraded by uploading the complete 0.1.1
offline package before attempting uninstall.

## 0.1.0 - 2026-07-17

- First device-scoped release for RT-AX86U_PRO, Merlin 3006.102.7_2,
  kernel 4.19.183, aarch64, and Koolshare 1.9.56.
- Added transactional subscription parsing and configuration generation for
  sing-box 1.13.14.
- Added IPv4 LAN TCP REDIRECT with opt-in UDP TPROXY; IPv6, router OUTPUT and
  LAN DNS remain untouched.
- Added exact-PID lifecycle control, owned firewall/policy state, crash
  fail-open watchdog, JFFS mount hooks, and bounded temporary logs.
- Added Koolshare WebUI, status, hidden subscription fields, node selection,
  scheduling, and redacted management/core logs.
- Added deterministic offline packaging, source provenance, licensing, and
  automated Go, WebUI, package, and lifecycle safety tests.
- Added strict subscription memory/shape ceilings and secret-safe parser
  errors for untrusted remote JSON, YAML, Base64 and URI inputs.
- Added last-applied setting shadows and a fail-open recovery state so a
  failed transaction cannot pair old core state with newly submitted UDP or
  routing settings during automatic firewall events.
