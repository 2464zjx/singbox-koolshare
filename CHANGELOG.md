# Changelog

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
