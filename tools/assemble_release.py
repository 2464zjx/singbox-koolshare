#!/usr/bin/env python3
"""Assemble the reviewed release, checksums, and complete file manifest."""

from __future__ import annotations

import argparse
import hashlib
import os
from pathlib import Path, PurePosixPath
import shutil
import stat
import tarfile


PROJECT_ROOT = Path(__file__).resolve().parents[1]
WORKSPACE_ROOT = PROJECT_ROOT.parents[1]
EXPECTED_OUTPUT = WORKSPACE_ROOT / "outputs"
SOURCE_DIR_NAME = "singbox-koolshare-0.1.1-source"
SKIP_DIRS = {".git", "__pycache__", ".pytest_cache", "dist"}


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def safe_output(path: Path) -> Path:
    resolved = path.resolve()
    expected = EXPECTED_OUTPUT.resolve()
    if resolved != expected or resolved.parent != WORKSPACE_ROOT.resolve():
        raise SystemExit(f"refusing unexpected release directory: {resolved}")
    return resolved


def ignored(_directory: str, names: list[str]) -> set[str]:
    return {name for name in names if name in SKIP_DIRS or name.endswith(".pyc")}


def verify_source_tree(root: Path) -> None:
    for item in root.rglob("*"):
        if item.is_symlink():
            raise SystemExit(f"release source tree contains a symbolic link: {item}")


def package_manifest(package: Path) -> list[str]:
    lines = ["# Offline package members", "# mode size sha256 path"]
    with tarfile.open(package, "r:gz") as archive:
        members = sorted(archive.getmembers(), key=lambda member: member.name)
        for member in members:
            pure = PurePosixPath(member.name)
            if member.name.startswith("/") or ".." in pure.parts:
                raise SystemExit(f"unsafe package member: {member.name}")
            mode = f"{member.mode & 0o777:04o}"
            if member.isdir():
                lines.append(f"d {mode} {0:>10} {'-':64} {member.name.rstrip('/')}/")
                continue
            if not member.isfile():
                raise SystemExit(f"unsupported package member: {member.name}")
            stream = archive.extractfile(member)
            if stream is None:
                raise SystemExit(f"cannot read package member: {member.name}")
            digest = hashlib.sha256(stream.read()).hexdigest()
            lines.append(f"f {mode} {member.size:>10} {digest} {member.name}")
    return lines


def source_manifest(root: Path) -> list[str]:
    lines = ["# Complete project source tree", "# type size sha256 path"]
    entries = sorted(root.rglob("*"), key=lambda item: item.relative_to(root).as_posix())
    for item in entries:
        relative = item.relative_to(root).as_posix()
        if item.is_dir():
            lines.append(f"d {0:>10} {'-':64} {SOURCE_DIR_NAME}/{relative}/")
        elif item.is_file():
            lines.append(
                f"f {item.stat().st_size:>10} {sha256_file(item)} "
                f"{SOURCE_DIR_NAME}/{relative}"
            )
        else:
            raise SystemExit(f"unsupported source-tree entry: {item}")
    return lines


def copy_required(source: Path, target: Path) -> None:
    if not source.is_file():
        raise SystemExit(f"missing release input: {source}")
    shutil.copy2(source, target)


def remove_readonly_path(function, path: str, _error) -> None:
    """Let repeated Windows release assembly remove copied read-only notices."""
    os.chmod(path, stat.S_IREAD | stat.S_IWRITE)
    function(path)


def assemble(output: Path, core_source: Path, upstream_source: Path | None,
             security_report: Path | None) -> None:
    output = safe_output(output)
    if output.exists():
        shutil.rmtree(output, onerror=remove_readonly_path)
    output.mkdir(parents=True)

    package = PROJECT_ROOT / "dist" / "singbox.tar.gz"
    project_archive = PROJECT_ROOT / "dist" / f"{SOURCE_DIR_NAME}.tar.gz"
    copy_required(package, output / "singbox.tar.gz")
    copy_required(project_archive, output / project_archive.name)
    copy_required(core_source.resolve(), output / "sing-box-1.13.14-corresponding-source.tar.gz")
    if upstream_source is not None:
        copy_required(upstream_source.resolve(), output / "sing-box-1.13.14-upstream-source.tar.gz")

    source_tree = output / SOURCE_DIR_NAME
    shutil.copytree(PROJECT_ROOT, source_tree, ignore=ignored)
    verify_source_tree(source_tree)

    copy_required(PROJECT_ROOT / "INSTALL.zh-CN.md", output / "安装说明.md")
    copy_required(PROJECT_ROOT / "BUILD.zh-CN.md", output / "打包命令.md")
    copy_required(PROJECT_ROOT / "TESTING.md", output / "TESTING.md")
    if security_report is not None and security_report.is_file():
        copy_required(security_report.resolve(), output / "SECURITY_AUDIT.md")

    manifest_lines = source_manifest(source_tree)
    manifest_lines.extend(["", *package_manifest(output / "singbox.tar.gz"), ""])
    (output / "FILE_MANIFEST.txt").write_text("\n".join(manifest_lines), encoding="utf-8", newline="\n")

    checksum_files = sorted(
        item for item in output.iterdir()
        if item.is_file() and item.name != "SHA256SUMS.txt"
    )
    checksum_lines = [f"{sha256_file(item)}  {item.name}" for item in checksum_files]
    (output / "SHA256SUMS.txt").write_text(
        "\n".join(checksum_lines) + "\n", encoding="utf-8", newline="\n"
    )

    print(f"release assembled at {output}")
    for item in sorted(output.iterdir(), key=lambda value: value.name):
        if item.is_file():
            print(f"{sha256_file(item)}  {item.name}  {item.stat().st_size}")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--core-source", required=True, type=Path)
    parser.add_argument("--upstream-source", type=Path)
    parser.add_argument("--security-report", type=Path)
    args = parser.parse_args()
    assemble(args.output, args.core_source, args.upstream_source, args.security_report)


if __name__ == "__main__":
    main()
