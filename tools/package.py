#!/usr/bin/env python3
"""Create a deterministic Koolshare offline package with POSIX metadata."""

from __future__ import annotations

import argparse
import gzip
import io
import os
from pathlib import Path
import tarfile


PROJECT_ROOT = Path(__file__).resolve().parents[1]
DEFAULT_SOURCE = PROJECT_ROOT / "plugin" / "singbox"
DEFAULT_OUTPUT = PROJECT_ROOT / "dist" / "singbox.tar.gz"
EXECUTABLE_NAMES = {"install.sh", "uninstall.sh"}
EXECUTABLE_DIRS = {"bin", "init.d", "scripts"}
BINARY_SUFFIXES = {".png", ".srs"}


def mode_for(relative: Path, is_directory: bool) -> int:
    if is_directory:
        return 0o755
    if relative.name in EXECUTABLE_NAMES or relative.parts[0] in EXECUTABLE_DIRS:
        return 0o755
    return 0o644


def payload_for(path: Path, relative: Path) -> bytes:
    data = path.read_bytes()
    if relative.parts[0] == "bin" or relative.suffix.lower() in BINARY_SUFFIXES:
        return data
    if b"\x00" not in data:
        return data.replace(b"\r\n", b"\n").replace(b"\r", b"\n")
    return data


def tar_info(name: str, mode: int, size: int = 0, is_directory: bool = False) -> tarfile.TarInfo:
    info = tarfile.TarInfo(name + ("/" if is_directory and not name.endswith("/") else ""))
    info.type = tarfile.DIRTYPE if is_directory else tarfile.REGTYPE
    info.mode = mode
    info.uid = 0
    info.gid = 0
    info.uname = "root"
    info.gname = "root"
    info.mtime = int(os.environ.get("SOURCE_DATE_EPOCH", "0"))
    info.size = 0 if is_directory else size
    return info


def create_package(source: Path, output: Path) -> None:
    if not (source / "install.sh").is_file() or not (source / ".valid").is_file():
        raise SystemExit(f"not a singbox package root: {source}")

    entries = sorted(source.rglob("*"), key=lambda item: item.relative_to(source).as_posix())
    for entry in entries:
        if entry.is_symlink():
            raise SystemExit(f"symbolic links are not allowed in the offline package: {entry}")

    output.parent.mkdir(parents=True, exist_ok=True)
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w", format=tarfile.USTAR_FORMAT) as archive:
        archive.addfile(tar_info("singbox", 0o755, is_directory=True))
        for entry in entries:
            relative = entry.relative_to(source)
            archive_name = "singbox/" + relative.as_posix()
            if entry.is_dir():
                archive.addfile(tar_info(archive_name, mode_for(relative, True), is_directory=True))
                continue
            if not entry.is_file():
                raise SystemExit(f"unsupported package entry: {entry}")
            payload = payload_for(entry, relative)
            archive.addfile(
                tar_info(archive_name, mode_for(relative, False), size=len(payload)),
                io.BytesIO(payload),
            )

    with output.open("wb") as destination:
        with gzip.GzipFile(filename="", mode="wb", fileobj=destination, mtime=0, compresslevel=9) as compressed:
            compressed.write(buffer.getvalue())
    print(output.resolve())


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--source", type=Path, default=DEFAULT_SOURCE)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    args = parser.parse_args()
    create_package(args.source.resolve(), args.output.resolve())


if __name__ == "__main__":
    main()

