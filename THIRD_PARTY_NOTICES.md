# Third-party notices

The offline package contains a statically linked sing-box `v1.13.14` ARM64
binary built from upstream commit
`25a600db24f7680ad9806ce5427bd0ab8afe1114`. Its upstream GPL notice is
preserved in `singbox/licenses/LICENSE-sing-box`. The complete corresponding
source archive is distributed alongside the plugin; its checksum and exact
build command are recorded in `SOURCES.md`,
`singbox/licenses/CORRESPONDING_SOURCE.txt`, and
`singbox/licenses/BUILDINFO-sing-box-core.txt`.

The actual binary reports 53 linked Go modules and no replacements. Complete
module sources are in the corresponding-source archive. Per-module legal files
are retained under `singbox/licenses/core-dependencies/`; an installation-safe
combined copy is `singbox/licenses/LICENSES-core-dependencies.txt`. The exact
dependency list and CycloneDX 1.5 SBOM are preserved as
`DEPENDENCIES-sing-box-core.csv` and `SBOM-sing-box-core.cdx.json`. Go 1.26.5's
BSD license and patent grant are included as `LICENSE-Go-1.26.5` and
`PATENTS-Go-1.26.5`. The automated scan found no module archive without a
top-level LICENSE/COPYING/NOTICE-like legal file.

The subscription helper links `gopkg.in/yaml.v3 v3.0.1`. Its license and
notice are preserved in `singbox/licenses/LICENSE-yaml.v3` and
`singbox/licenses/NOTICE-yaml.v3`.

The `geosite-cn.srs`, `geoip-cn.srs`, and derived `geoip-cn.txt` artifacts are
redistributed from the pinned SagerNet rule-set repositories listed in
`SOURCES.md`. Their GPL notices are preserved in
`singbox/licenses/LICENSE-sing-geosite` and
`singbox/licenses/LICENSE-sing-geoip`.

No fancyss source file or binary is included. fancyss was used only to study
the public Koolshare plugin conventions and lifecycle behavior.
