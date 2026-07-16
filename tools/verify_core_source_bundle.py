#!/usr/bin/env python3
"""Verify the sing-box corresponding-source tree and its release binary."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import subprocess
import sys
import tarfile
import zipfile


EXPECTED_BINARY_SHA256 = "1db8e8e8815ae97a1a67bf284d223466c72fe73315f238ef211bb6d87781c3b8"
EXPECTED_COMMIT = "25a600db24f7680ad9806ce5427bd0ab8afe1114"
EXPECTED_GO = "go1.26.5"
EXPECTED_TAGS = "with_quic,with_utls,badlinkname,tfogo_checklinkname0"


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def fail(message: str) -> None:
    raise RuntimeError(message)


def verify_tree(root: Path, binary: Path, go: Path, plugin_licenses: Path) -> None:
    required = [
        "README.md", "build/build-linux-arm64.sh", "build/build-linux-arm64.ps1",
        "go-toolchain/LICENSE", "go-toolchain/PATENTS", "go-toolchain/VERSION",
        "metadata/go-version-m.json", "metadata/dependencies.lock.json",
        "metadata/dependencies.csv", "metadata/sbom.cdx.json",
        "metadata/MISSING-LICENSES.txt", "metadata/SHA256SUMS",
        "src/sing-box/go.mod", "src/sing-box/go.sum", "src/sing-box/LICENSE",
    ]
    for relative in required:
        if not (root / relative).is_file():
            fail(f"missing source-bundle file: {relative}")

    if sha256(binary) != EXPECTED_BINARY_SHA256:
        fail("release binary SHA-256 does not match the recorded core")
    process = subprocess.run(
        [str(go), "version", "-m", "-json", str(binary)],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, encoding="utf-8",
    )
    if process.returncode:
        fail(f"go version failed: {process.stderr}")
    actual_build = json.loads(process.stdout)
    recorded_build = json.loads((root / "metadata/go-version-m.json").read_text(encoding="utf-8"))
    if actual_build != recorded_build:
        fail("recorded go-version metadata differs from the release binary")
    settings = {item["Key"]: item["Value"] for item in actual_build["Settings"]}
    if actual_build.get("GoVersion") != EXPECTED_GO or settings.get("-tags") != EXPECTED_TAGS:
        fail("unexpected Go version or build tags")

    lock = json.loads((root / "metadata/dependencies.lock.json").read_text(encoding="utf-8"))
    modules = lock.get("linked_modules") or []
    if lock.get("source_commit") != EXPECTED_COMMIT or len(modules) != 53:
        fail("unexpected source commit or linked module count")
    if lock.get("linked_module_count") != len(modules):
        fail("linked module count is internally inconsistent")
    identities = {(item["path"], item["version"]) for item in modules}
    if len(identities) != len(modules):
        fail("duplicate linked modules")

    for item in modules:
        source_dir = root / item["source_directory"]
        if not source_dir.is_dir():
            fail(f"missing module source: {item['source_directory']}")
        proxy_dir = root / "module-proxy"
        escaped_path = "".join("!" + c.lower() if c.isupper() else c for c in item["path"])
        escaped_version = "".join("!" + c.lower() if c.isupper() else c for c in item["version"])
        archive = proxy_dir.joinpath(*escaped_path.split("/"), "@v", escaped_version + ".zip")
        if not archive.is_file() or sha256(archive) != item["proxy_zip_sha256"]:
            fail(f"missing or modified module proxy ZIP: {item['path']}@{item['version']}")
        with zipfile.ZipFile(archive) as source_zip:
            expected_prefix = f"{item['path']}@{item['version']}/"
            if not source_zip.namelist() or any(
                not name.startswith(expected_prefix) for name in source_zip.namelist()
            ):
                fail(f"invalid module ZIP root: {item['path']}@{item['version']}")
        if not item.get("license_files"):
            fail(f"module has no captured legal file: {item['path']}@{item['version']}")

    missing_report = (root / "metadata/MISSING-LICENSES.txt").read_text(encoding="utf-8")
    if not missing_report.startswith("No missing top-level module legal files"):
        fail("source bundle reports missing module legal files")

    manifest_path = root / "metadata/SHA256SUMS"
    expected_files: set[str] = set()
    for line in manifest_path.read_text(encoding="utf-8").splitlines():
        digest, relative = line.split("  ", 1)
        path = root / PurePosixPath(relative)
        if not path.is_file() or sha256(path) != digest:
            fail(f"source bundle checksum mismatch: {relative}")
        expected_files.add(relative)
    actual_files = {
        path.relative_to(root).as_posix() for path in root.rglob("*")
        if path.is_file() and path != manifest_path
    }
    if actual_files != expected_files:
        fail("source bundle manifest does not cover exactly every file")

    sbom = json.loads((root / "metadata/sbom.cdx.json").read_text(encoding="utf-8"))
    if sbom.get("bomFormat") != "CycloneDX" or len(sbom.get("components", [])) != 53:
        fail("invalid or incomplete CycloneDX SBOM")

    top_level_legal = [
        "LICENSE-Go-1.26.5", "PATENTS-Go-1.26.5",
        "LICENSES-core-dependencies.txt",
        "BUILDINFO-sing-box-core.txt", "DEPENDENCIES-sing-box-core.csv",
        "SBOM-sing-box-core.cdx.json", "CORRESPONDING_SOURCE.txt",
    ]
    for name in top_level_legal:
        if not (plugin_licenses / name).is_file():
            fail(f"missing install-safe legal file: {name}")
    legal_dirs = [path for path in (plugin_licenses / "core-dependencies").iterdir()
                  if path.is_dir()]
    if len(legal_dirs) != 55:  # Go toolchain + sing-box + 53 linked modules
        fail(f"unexpected legal-directory count: {len(legal_dirs)}")


def verify_archive(archive: Path, root_name: str) -> None:
    seen: set[str] = set()
    with tarfile.open(archive, "r:gz") as stream:
        for member in stream:
            pure = PurePosixPath(member.name)
            if (member.name.startswith("/") or ".." in pure.parts or not pure.parts
                    or pure.parts[0] != root_name):
                fail(f"unsafe archive member: {member.name}")
            if member.name in seen or member.issym() or member.islnk() or member.isdev():
                fail(f"unsupported or duplicate archive member: {member.name}")
            seen.add(member.name)
    if f"{root_name}/metadata/dependencies.lock.json" not in seen:
        fail("archive lacks dependency lock metadata")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--bundle", required=True, type=Path)
    parser.add_argument("--archive", required=True, type=Path)
    parser.add_argument("--binary", required=True, type=Path)
    parser.add_argument("--go", required=True, type=Path)
    parser.add_argument("--plugin-licenses", required=True, type=Path)
    args = parser.parse_args()
    bundle = args.bundle.resolve()
    verify_tree(bundle, args.binary.resolve(), args.go.resolve(), args.plugin_licenses.resolve())
    verify_archive(args.archive.resolve(), bundle.name)
    print(
        f"source bundle OK: 53 linked modules, 55 legal sets, "
        f"archive SHA-256 {sha256(args.archive.resolve())}"
    )
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (RuntimeError, OSError, ValueError, KeyError, json.JSONDecodeError,
            zipfile.BadZipFile, tarfile.TarError) as error:
        print(f"error: {error}", file=sys.stderr)
        raise SystemExit(1)
