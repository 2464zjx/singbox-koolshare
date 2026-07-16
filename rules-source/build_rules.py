#!/usr/bin/env python3
"""Rebuild the runtime CN rule artifacts from their editable JSON form."""

from __future__ import annotations

import argparse
import ipaddress
import json
from pathlib import Path
import subprocess
import tempfile


def ipv4_cidrs(source: Path) -> list[str]:
    document = json.loads(source.read_text(encoding="utf-8"))
    if document.get("version") != 1 or not isinstance(document.get("rules"), list):
        raise SystemExit(f"unsupported rule-set JSON: {source}")
    result: set[str] = set()
    for rule in document["rules"]:
        if not isinstance(rule, dict):
            continue
        for value in rule.get("ip_cidr", []):
            network = ipaddress.ip_network(value, strict=True)
            if network.version == 4:
                result.add(str(network))
    return sorted(result)


def compile_one(core: Path, source: Path, destination: Path) -> None:
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(
        prefix=f".{destination.name}.", dir=destination.parent, delete=False
    ) as temporary:
        temporary_path = Path(temporary.name)
    try:
        subprocess.run(
            [str(core), "rule-set", "compile", "--output", str(temporary_path), str(source)],
            check=True,
        )
        temporary_path.replace(destination)
    finally:
        temporary_path.unlink(missing_ok=True)


def main() -> None:
    root = Path(__file__).resolve().parent
    parser = argparse.ArgumentParser()
    parser.add_argument("--sing-box", required=True, type=Path)
    parser.add_argument(
        "--output", type=Path, default=root.parent / "plugin" / "singbox" / "rules"
    )
    args = parser.parse_args()
    core = args.sing_box.resolve()
    output = args.output.resolve()
    if not core.is_file():
        raise SystemExit(f"sing-box executable not found: {core}")

    compile_one(core, root / "geosite-cn.json", output / "geosite-cn.srs")
    compile_one(core, root / "geoip-cn.json", output / "geoip-cn.srs")
    cidrs = ipv4_cidrs(root / "geoip-cn.json")
    (output / "geoip-cn.txt").write_text("\n".join(cidrs) + "\n", encoding="utf-8", newline="\n")
    print(f"rebuilt 2 SRS files and {len(cidrs)} IPv4 CIDRs in {output}")


if __name__ == "__main__":
    main()
