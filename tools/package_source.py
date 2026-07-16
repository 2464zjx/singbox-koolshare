#!/usr/bin/env python3
"""Create a deterministic archive of the complete plugin project source."""

from __future__ import annotations

import argparse
import gzip
import io
import os
from pathlib import Path
import tarfile


PROJECT_ROOT = Path(__file__).resolve().parents[1]
PREFIX = "singbox-koolshare-0.1.0-source"
SKIP_PARTS = {".git", "__pycache__", ".pytest_cache", "dist"}


def skipped(relative: Path) -> bool:
    return any(part in SKIP_PARTS for part in relative.parts) or relative.suffix == ".pyc"


def mode_for(relative: Path, directory: bool) -> int:
    if directory:
        return 0o755
    if relative.suffix in {".sh", ".py"}:
        return 0o755
    if relative.parts[:3] == ("plugin", "singbox", "bin"):
        return 0o755
    if relative.name in {"install.sh", "uninstall.sh"}:
        return 0o755
    return 0o644


def info(name: str, mode: int, size: int = 0, directory: bool = False) -> tarfile.TarInfo:
    member = tarfile.TarInfo(name + ("/" if directory and not name.endswith("/") else ""))
    member.type = tarfile.DIRTYPE if directory else tarfile.REGTYPE
    member.mode = mode
    member.uid = member.gid = 0
    member.uname = member.gname = "root"
    member.mtime = int(os.environ.get("SOURCE_DATE_EPOCH", "0"))
    member.size = 0 if directory else size
    return member


def create(output: Path) -> None:
    entries = [
        item
        for item in PROJECT_ROOT.rglob("*")
        if not skipped(item.relative_to(PROJECT_ROOT))
    ]
    entries.sort(key=lambda item: item.relative_to(PROJECT_ROOT).as_posix())
    for entry in entries:
        if entry.is_symlink():
            raise SystemExit(f"source archive refuses symbolic link: {entry}")

    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w", format=tarfile.GNU_FORMAT) as archive:
        archive.addfile(info(PREFIX, 0o755, directory=True))
        for entry in entries:
            relative = entry.relative_to(PROJECT_ROOT)
            name = f"{PREFIX}/{relative.as_posix()}"
            if entry.is_dir():
                archive.addfile(info(name, mode_for(relative, True), directory=True))
            elif entry.is_file():
                payload = entry.read_bytes()
                archive.addfile(info(name, mode_for(relative, False), len(payload)), io.BytesIO(payload))
            else:
                raise SystemExit(f"unsupported source entry: {entry}")

    output.parent.mkdir(parents=True, exist_ok=True)
    with output.open("wb") as target:
        with gzip.GzipFile(filename="", mode="wb", fileobj=target, mtime=0, compresslevel=9) as compressed:
            compressed.write(buffer.getvalue())
    print(output.resolve())


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    create(args.output.resolve())


if __name__ == "__main__":
    main()
