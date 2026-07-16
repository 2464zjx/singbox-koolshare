# Release verification: singbox 0.1.1

Verification date: 2026-07-17.

## Passed checks

- POSIX `sh -n` syntax check for all plugin and test shell files.
- Static safety assertions: no `ip6tables`, router `OUTPUT` interception,
  system-chain flush, NVRAM write, `killall`, `command -v`, DNS port 53
  interception, or TUN setup in runtime scripts.
- WebUI inline JavaScript compile check and rogsoft nested status JSON check.
- Go helper tests and `go vet` using the vendored `gopkg.in/yaml.v3` source.
- Adversarial subscription-boundary tests for the 2 MiB combined input cap,
  64 KiB URI/decoded payload and scalar caps, JSON token/depth limits, YAML
  node/depth/alias limits, per-node budgets, 256-node ceiling and 2 MiB
  normalized-output ceiling. Error paths were checked not to echo secrets.
- Subscription/config generation compatibility checked by sing-box 1.13.14 for
  Shadowsocks, VMess, VLESS/Reality, Trojan, Hysteria2 and TUIC, including
  WebSocket and gRPC transports.
- Concurrent helper-output test, including 240 writes and readers observing
  only complete JSON documents.
- Simulated lifecycle tests for disabled and direct modes, exact target drift,
  TCP REDIRECT, opt-in UDP TPROXY, missing TPROXY fallback, firewall rebuild,
  exact PID ownership, detach ambiguity, crash fail-open, log capping, JFFS
  unmount filtering and core-first/rules-last ordering.
- Fault-injection tests for backup, commit, rollback and TERM interruption
  windows in apply/subscription transactions. These also verify that requested
  WebUI values are isolated from last-applied values until core and rules both
  succeed, and that failed disable/apply paths restore the truthful settings.
- Mixed-state recovery simulation proving an automatic firewall event removes
  interception and refuses to reattach it while status reports
  `recovery-required`; an explicit WebUI apply is required to leave that state.
- Deterministic concurrency tests proving WAN/NAT/mount rebuild hooks wait for
  the global action transaction, while stop remains synchronous for fail-open
  cleanup.
- Package validation for one `singbox/` root, safe paths, no links/devices,
  POSIX modes, LF text, required files, pinned artifacts, static AArch64 ELF
  binaries and no dynamic program interpreter.
- Two consecutive package builds were byte-identical.
- The subscription helper rebuilt byte-identically from vendored source.
- Both SRS files and the 5,643-entry IPv4 CIDR list rebuilt byte-identically
  from the editable JSON rule sources.
- The core corresponding-source bundle passed its full manifest, 53 linked
  module, 55 legal-set, module-proxy, SBOM and archive safety checks.
- The sing-box core was rebuilt offline with new empty `GOMODCACHE` and
  `GOCACHE`, `GOSUMDB=off` and only the bundled file `GOPROXY`; the result was
  byte-identical to the release binary.
- The target RT-AX86U_PRO was inspected over SSH before installation: model,
  firmware, kernel, architecture, Koolshare 1.9.56, ext4 JFFS layout, writable
  storage, DBus location and transparent-proxy conflict state matched the
  installer's requirements. fancyss 3.5.30 was installed but disabled.
- The packaged archive was uploaded only to `/tmp`, where its SHA-256 and all
  159 file members matched. The target router executed sing-box 1.13.14 and
  singbox-sub 0.1.1, accepted a minimal configuration, and parsed all 13 shell
  files with its own `/bin/sh`; temporary files were removed afterward.
- An isolated runtime test bound only `127.0.0.1:19090`, loaded the packaged
  geosite/geoip CN SRS files, and stayed running with 22,736 KiB `VmRSS`, 9
  threads and 11 open file descriptors. The router had 377,960 KiB available
  RAM and 1 GiB unused swap before the test. No SINGBOX iptables jump or policy
  route was created, and the process and all temporary files were removed.

## Pinned runtime artifacts

| Artifact | Size (bytes) | SHA-256 |
|---|---:|---|
| `plugin/singbox/bin/sing-box` | 26,738,814 | `1db8e8e8815ae97a1a67bf284d223466c72fe73315f238ef211bb6d87781c3b8` |
| `plugin/singbox/bin/singbox-sub` | 2,949,282 | `6ada67ec66b069bf8e2293761622c575b2a08f1c63c33bae7e47526275e05183` |
| `plugin/singbox/rules/geoip-cn.srs` | 33,920 | `bc1a9eb66f9c6a0fe9fc5300cf5b5e885e0f9eadd7213b085b767a95d6af3d2a` |
| `plugin/singbox/rules/geosite-cn.srs` | 53,669 | `41e7997ca834deb004217894b3e2c2943b590adf2811cb77e443e775b20c2ec9` |
| `plugin/singbox/rules/geoip-cn.txt` | 87,822 | `650b9ff3a5cdafdac7ffc21174e2a4959c19f73f409557eb76320e8f738b22c1` |
| `plugin/singbox/res/icon-singbox.png` | 39,983 | `9b990d60cc70d713beacf6e5e072169d8e51d6c5f028c2568657a8ae393cf066` |
| `sing-box-1.13.14-corresponding-source.tar.gz` | 121,485,088 | `fed11df9b0dcf1e908b53d915f89ba48cce1e1cd3cd773281a8d8643cc9d96e4` |

Final package and project-source archive hashes are recorded in the release
directory's `SHA256SUMS.txt` because documentation-only changes alter the
project-source archive during release assembly.

## Hardware checks still pending

- Actual Koolshare upload/install, upgrade and uninstall on the user's router.
- Real RT-AX86U_PRO traffic across its Broadcom acceleration path, WAN renew,
  reboot, TCP REDIRECT and optional UDP TPROXY.
- Dynamic symlink-attack injection: the Windows test filesystem used for this
  build did not expose POSIX symbolic links to the Git shell, so those two
  dynamic cases were skipped. The production scripts' symlink guards and
  static assertions passed.
- Interactions with AiMesh, Guest Network Pro, dual WAN, VPN Fusion,
  WireGuard, OpenVPN or unrecognized third-party transparent proxies. Those
  combinations are explicitly outside this release's tested scope.

The package is therefore labeled a device-scoped beta and should be enabled in
stages using `INSTALL.zh-CN.md`, with UDP left off during the first validation.
