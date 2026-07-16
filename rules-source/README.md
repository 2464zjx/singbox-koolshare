# Editable CN rule sources

This directory is the preferred form for modifying the three CN runtime
artifacts shipped in the plugin.

- `geosite-cn.json` was decompiled from the pinned `SagerNet/sing-geosite`
  `geosite-cn.srs` artifact at commit
  `006ecb2fad6de1a0bf3f92421afc7d65840d4aa7`.
- `geoip-cn.json` was decompiled from the pinned `SagerNet/sing-geoip`
  `geoip-cn.srs` artifact at commit
  `5605651c12ed5b2fcf3b5de580c041eb9d8d938e`.
- `geoip-cn.txt` is the sorted, unique list of every IPv4 CIDR in
  `geoip-cn.json`.

Rebuild using the same sing-box 1.13.14 core as the plugin:

```sh
python3 rules-source/build_rules.py \
  --sing-box plugin/singbox/bin/sing-box \
  --output plugin/singbox/rules
```

The build is checked during release by recompiling into a temporary directory
and comparing all three outputs byte for byte. The two upstream GPL notices
are included beside this file and in the runtime package.
