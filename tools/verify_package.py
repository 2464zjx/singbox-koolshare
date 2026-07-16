#!/usr/bin/env python3
"""Validate package layout, metadata, text format, and ARM64 ELF binaries."""

from __future__ import annotations

import argparse
import hashlib
from pathlib import PurePosixPath
import tarfile


REQUIRED = {
    "singbox/.valid",
    "singbox/version",
    "singbox/install.sh",
    "singbox/uninstall.sh",
    "singbox/bin/sing-box",
    "singbox/bin/singbox-sub",
    "singbox/init.d/S99singbox.sh",
    "singbox/init.d/N99singbox.sh",
    "singbox/init.d/M99singbox.sh",
    "singbox/init.d/U99singbox.sh",
    "singbox/webs/Module_singbox.asp",
    "singbox/res/icon-singbox.png",
    "singbox/scripts/singbox_base.sh",
    "singbox/scripts/singbox_config.sh",
    "singbox/scripts/singbox_generate.sh",
    "singbox/scripts/singbox_hook.sh",
    "singbox/scripts/singbox_service.sh",
    "singbox/scripts/singbox_status.sh",
    "singbox/scripts/singbox_subscribe.sh",
    "singbox/rules/geosite-cn.srs",
    "singbox/rules/geoip-cn.srs",
    "singbox/rules/geoip-cn.txt",
    "singbox/licenses/LICENSE-plugin",
    "singbox/licenses/LICENSE-Go-1.26.5",
    "singbox/licenses/PATENTS-Go-1.26.5",
    "singbox/licenses/LICENSES-core-dependencies.txt",
    "singbox/licenses/BUILDINFO-sing-box-core.txt",
    "singbox/licenses/DEPENDENCIES-sing-box-core.csv",
    "singbox/licenses/SBOM-sing-box-core.cdx.json",
    "singbox/licenses/LICENSE-sing-box",
    "singbox/licenses/LICENSE-sing-geoip",
    "singbox/licenses/LICENSE-sing-geosite",
    "singbox/licenses/LICENSE-yaml.v3",
    "singbox/licenses/NOTICE-yaml.v3",
    "singbox/licenses/CORRESPONDING_SOURCE.txt",
    "singbox/licenses/SOURCES.txt",
}
EXECUTABLE_PREFIXES = ("singbox/bin/", "singbox/init.d/", "singbox/scripts/")
TEXT_SUFFIXES = (".sh", ".asp", ".txt")
PINNED_SHA256 = {
    "singbox/bin/sing-box": "1db8e8e8815ae97a1a67bf284d223466c72fe73315f238ef211bb6d87781c3b8",
    "singbox/bin/singbox-sub": "1409fefd535d131ed9a63ac71a378e8b333e399fa0613a5b46c7c9c90c1ee43e",
    "singbox/res/icon-singbox.png": "9b990d60cc70d713beacf6e5e072169d8e51d6c5f028c2568657a8ae393cf066",
    "singbox/rules/geoip-cn.srs": "bc1a9eb66f9c6a0fe9fc5300cf5b5e885e0f9eadd7213b085b767a95d6af3d2a",
    "singbox/rules/geosite-cn.srs": "41e7997ca834deb004217894b3e2c2943b590adf2811cb77e443e775b20c2ec9",
    "singbox/rules/geoip-cn.txt": "650b9ff3a5cdafdac7ffc21174e2a4959c19f73f409557eb76320e8f738b22c1",
}


def validate_elf_arm64(data: bytes, name: str) -> None:
    if len(data) < 64 or data[:4] != b"\x7fELF":
        raise SystemExit(f"{name} is not an ELF binary")
    if data[4] != 2 or data[5] != 1 or int.from_bytes(data[18:20], "little") != 183:
        raise SystemExit(f"{name} is not a little-endian ELF64 AArch64 binary")
    program_offset = int.from_bytes(data[32:40], "little")
    program_entry_size = int.from_bytes(data[54:56], "little")
    program_count = int.from_bytes(data[56:58], "little")
    if program_entry_size < 56 or program_offset + program_entry_size * program_count > len(data):
        raise SystemExit(f"{name} has an invalid ELF program-header table")
    for index in range(program_count):
        offset = program_offset + index * program_entry_size
        if int.from_bytes(data[offset : offset + 4], "little") == 3:  # PT_INTERP
            raise SystemExit(f"{name} requires a dynamic program interpreter")


def validate(path: str) -> None:
    seen: set[str] = set()
    regular: set[str] = set()
    with tarfile.open(path, "r:gz") as archive:
        for member in archive.getmembers():
            name = member.name.rstrip("/")
            pure = PurePosixPath(name)
            if member.name.startswith("/") or "\\" in member.name or ".." in pure.parts:
                raise SystemExit(f"unsafe archive path: {member.name}")
            if not pure.parts or pure.parts[0] != "singbox":
                raise SystemExit(f"entry outside singbox/: {member.name}")
            if name in seen:
                raise SystemExit(f"duplicate archive entry: {name}")
            seen.add(name)
            if member.issym() or member.islnk() or member.isdev():
                raise SystemExit(f"unsupported archive entry type: {member.name}")
            if member.isdir():
                if member.mode & 0o777 != 0o755:
                    raise SystemExit(f"bad directory mode {member.mode:o}: {member.name}")
                continue
            if not member.isfile():
                raise SystemExit(f"unsupported archive entry: {member.name}")
            regular.add(name)
            should_execute = name in {"singbox/install.sh", "singbox/uninstall.sh"} or name.startswith(EXECUTABLE_PREFIXES)
            expected_mode = 0o755 if should_execute else 0o644
            if member.mode & 0o777 != expected_mode:
                raise SystemExit(f"bad mode {member.mode:o}, expected {expected_mode:o}: {member.name}")
            extracted = archive.extractfile(member)
            if extracted is None:
                raise SystemExit(f"cannot read archive member: {member.name}")
            data = extracted.read()
            expected_hash = PINNED_SHA256.get(name)
            if expected_hash and hashlib.sha256(data).hexdigest() != expected_hash:
                raise SystemExit(f"pinned artifact checksum mismatch: {name}")
            if name in {"singbox/bin/sing-box", "singbox/bin/singbox-sub"}:
                validate_elf_arm64(data, name)
            if name.endswith(TEXT_SUFFIXES) or name.endswith("/.valid") or name.endswith("/version"):
                if b"\r" in data:
                    raise SystemExit(f"CR line ending found: {member.name}")
                if b"\x00" in data:
                    raise SystemExit(f"NUL byte found in text file: {member.name}")

        missing = sorted(REQUIRED - regular)
        if missing:
            raise SystemExit("missing required package entries: " + ", ".join(missing))
        valid = archive.extractfile("singbox/.valid")
        version = archive.extractfile("singbox/version")
        if valid is None or valid.read().strip() != b"hnd":
            raise SystemExit(".valid must contain hnd")
        if version is None or version.read().strip() != b"0.1.0":
            raise SystemExit("unexpected plugin version")
    print(f"OK: {path} ({len(regular)} files)")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("package")
    args = parser.parse_args()
    validate(args.package)


if __name__ == "__main__":
    main()
