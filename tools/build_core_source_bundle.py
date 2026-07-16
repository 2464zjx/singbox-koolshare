#!/usr/bin/env python3
"""Build an auditable corresponding-source bundle for the bundled sing-box core.

The linked module set comes exclusively from ``go version -m -json`` on the
actual release binary.  Every module is fetched at that exact version into an
isolated module cache, its Go checksum is verified, and both the canonical Go
module proxy files and an inspectable source tree are retained.
"""

from __future__ import annotations

import argparse
import csv
import gzip
import hashlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
from typing import Any
from urllib.parse import quote
import zipfile


CORE_MODULE = "github.com/sagernet/sing-box"
CORE_VERSION = "1.13.14"
CORE_COMMIT = "25a600db24f7680ad9806ce5427bd0ab8afe1114"
CORE_SHA256 = "1db8e8e8815ae97a1a67bf284d223466c72fe73315f238ef211bb6d87781c3b8"
GO_VERSION = "go1.26.5"
BUILD_TAGS = "with_quic,with_utls,badlinkname,tfogo_checklinkname0"
LDFLAGS = (
    "-X github.com/sagernet/sing-box/constant.Version=1.13.14 "
    "-X internal/godebug.defaultGODEBUG=multipathtcp=0 "
    "-checklinkname=0 -s -w -buildid="
)
LEGAL_NAME = re.compile(
    r"^(?:licen[cs]e|copying|notice|copyright|authors?|patents?)(?:[._-].*)?$",
    re.IGNORECASE,
)


def run(command: list[str], *, cwd: Path | None = None,
        env: dict[str, str] | None = None) -> str:
    result = subprocess.run(
        command,
        cwd=cwd,
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    if result.returncode:
        raise RuntimeError(
            f"command failed ({result.returncode}): {' '.join(command)}\n"
            f"stdout:\n{result.stdout}\nstderr:\n{result.stderr}"
        )
    return result.stdout


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def escape_module(value: str) -> str:
    """Implement Go's module.EscapePath/EscapeVersion uppercase escaping."""
    result: list[str] = []
    for char in value:
        if "A" <= char <= "Z":
            result.extend(("!", char.lower()))
        else:
            result.append(char)
    return "".join(result)


def safe_component(value: str) -> str:
    result = re.sub(r"[^A-Za-z0-9._+-]+", "_", value).strip("._")
    return result or "module"


def write_text(path: Path, value: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(value.replace("\r\n", "\n"), encoding="utf-8", newline="\n")


def remove_tree(path: Path) -> None:
    """Remove Go caches on Windows, where extracted module files are read-only."""
    def make_writable_and_retry(function: Any, name: str, _error: Any) -> None:
        os.chmod(name, stat.S_IWRITE | stat.S_IREAD)
        function(name)

    if path.exists():
        shutil.rmtree(path, onerror=make_writable_and_retry)


def dump_json(path: Path, value: Any) -> None:
    write_text(path, json.dumps(value, ensure_ascii=False, indent=2) + "\n")


def validate_binary_metadata(go: Path, binary: Path, source: Path) -> dict[str, Any]:
    binary_hash = sha256_file(binary)
    if binary_hash != CORE_SHA256:
        raise RuntimeError(
            f"unexpected core SHA-256: {binary_hash}; expected {CORE_SHA256}"
        )
    metadata = json.loads(run([str(go), "version", "-m", "-json", str(binary)]))
    if metadata.get("GoVersion") != GO_VERSION:
        raise RuntimeError(f"unexpected Go version: {metadata.get('GoVersion')}")
    main = metadata.get("Main") or {}
    if main.get("Path") != CORE_MODULE:
        raise RuntimeError(f"unexpected main module: {main}")
    settings = {item["Key"]: item["Value"] for item in metadata.get("Settings", [])}
    expected = {
        "CGO_ENABLED": "0",
        "GOOS": "linux",
        "GOARCH": "arm64",
        "GOARM64": "v8.0",
        "-buildmode": "exe",
        "-compiler": "gc",
        "-tags": BUILD_TAGS,
        "-trimpath": "true",
    }
    for key, value in expected.items():
        if settings.get(key) != value:
            raise RuntimeError(
                f"unexpected build setting {key}: {settings.get(key)!r}; expected {value!r}"
            )
    revision = run(["git", "rev-parse", "HEAD"], cwd=source).strip()
    if revision != CORE_COMMIT:
        raise RuntimeError(f"unexpected sing-box source commit: {revision}")
    dirty = run(["git", "status", "--porcelain"], cwd=source)
    if dirty:
        raise RuntimeError("sing-box source worktree is dirty")
    deps = metadata.get("Deps") or []
    if not deps:
        raise RuntimeError("linked module metadata is empty")
    for dep in deps:
        if dep.get("Replace"):
            raise RuntimeError(f"replacement module requires explicit review: {dep}")
        if not dep.get("Version") or not dep.get("Sum"):
            raise RuntimeError(f"module lacks version or checksum: {dep}")
    return metadata


def export_main_source(source: Path, destination: Path) -> None:
    archive = subprocess.run(
        ["git", "archive", "--format=tar", CORE_COMMIT],
        cwd=source,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    if archive.returncode:
        raise RuntimeError(archive.stderr.decode("utf-8", "replace"))
    destination.mkdir(parents=True, exist_ok=True)
    with tarfile.open(fileobj=io.BytesIO(archive.stdout), mode="r:") as stream:
        for member in stream.getmembers():
            pure = PurePosixPath(member.name)
            if member.name.startswith("/") or ".." in pure.parts or member.issym() or member.islnk():
                raise RuntimeError(f"unsafe git archive entry: {member.name}")
        stream.extractall(destination)


def extract_module_zip(zip_path: Path, module: str, version: str, destination: Path) -> None:
    expected_prefix = f"{module}@{version}/"
    destination.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(zip_path) as archive:
        for item in archive.infolist():
            normalized = item.filename.replace("\\", "/")
            if not normalized.startswith(expected_prefix):
                raise RuntimeError(f"unexpected module zip prefix: {normalized}")
            relative = normalized[len(expected_prefix):]
            if not relative:
                continue
            pure = PurePosixPath(relative)
            if relative.startswith("/") or ".." in pure.parts:
                raise RuntimeError(f"unsafe module zip entry: {normalized}")
            target = destination.joinpath(*pure.parts)
            if item.is_dir():
                target.mkdir(parents=True, exist_ok=True)
                continue
            target.parent.mkdir(parents=True, exist_ok=True)
            with archive.open(item) as source, target.open("wb") as output:
                shutil.copyfileobj(source, output)


def legal_files(source: Path) -> list[Path]:
    candidates: list[tuple[int, Path]] = []
    for path in source.rglob("*"):
        if not path.is_file() or not LEGAL_NAME.match(path.name):
            continue
        relative = path.relative_to(source)
        if any(part.lower() in {"vendor", "testdata", ".git"} for part in relative.parts[:-1]):
            continue
        candidates.append((len(relative.parts), path))
    if not candidates:
        return []
    minimum = min(depth for depth, _ in candidates)
    return sorted(path for depth, path in candidates if depth == minimum)


def copy_legal_set(source: Path, destination: Path, metadata_text: str) -> list[str]:
    destination.mkdir(parents=True, exist_ok=True)
    copied: list[str] = []
    for path in legal_files(source):
        relative = path.relative_to(source).as_posix()
        target_name = safe_component(relative.replace("/", "__"))
        target = destination / target_name
        shutil.copy2(path, target)
        copied.append(target_name)
    write_text(destination / "METADATA.txt", metadata_text)
    return copied


def write_aggregate_licenses(license_root: Path, destination: Path) -> None:
    lines = [
        "sing-box core and linked Go module licenses",
        "===========================================",
        "",
        "This file is an installation-safe aggregation of the legal files in",
        "licenses/core-dependencies/. Module sources and canonical proxy URLs are",
        "recorded in each section. Formatting markers are not part of the licenses.",
        "",
    ]
    for module_dir in sorted(path for path in license_root.iterdir() if path.is_dir()):
        metadata = (module_dir / "METADATA.txt").read_text(encoding="utf-8")
        lines.extend(("", "=" * 78, metadata.rstrip(), "=" * 78, ""))
        legal = sorted(path for path in module_dir.iterdir()
                       if path.is_file() and path.name != "METADATA.txt")
        if not legal:
            lines.append("[No LICENSE/COPYING/NOTICE-like file was present in the module archive.]")
            continue
        for path in legal:
            lines.extend((f"--- {path.name} ---", ""))
            lines.append(path.read_text(encoding="utf-8", errors="replace").rstrip())
            lines.append("")
    write_text(destination, "\n".join(lines).rstrip() + "\n")


def build_scripts(root: Path) -> None:
    shell = f'''#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
GO=${{GO:-go}}
OUT=${{1:-"$ROOT/../sing-box-1.13.14-linux-arm64"}}
MODCACHE="${{TMPDIR:-/tmp}}/singbox-1.13.14-build-modcache.$$"
BUILDCACHE="${{TMPDIR:-/tmp}}/singbox-1.13.14-build-cache.$$"
cleanup() {{ rm -rf "$MODCACHE" "$BUILDCACHE"; }}
trap cleanup EXIT HUP INT TERM

test "$($GO version | awk '{{print $3}}')" = "{GO_VERSION}" || {{
    echo "Go {GO_VERSION} is required" >&2
    exit 1
}}

mkdir -p "$MODCACHE" "$BUILDCACHE" "$(dirname -- "$OUT")"
export GOTOOLCHAIN=local
export GOENV=off
export GOWORK=off
export GOFLAGS=
export GOMODCACHE="$MODCACHE"
export GOCACHE="$BUILDCACHE"
export GOPROXY="file://$ROOT/module-proxy"
export GOSUMDB=off
export CGO_ENABLED=0
export GOOS=linux
export GOARCH=arm64
export GOARM64=v8.0

cd "$ROOT/src/sing-box"
"$GO" build -buildvcs=false -trimpath \\
    -tags "{BUILD_TAGS}" \\
    -ldflags "{LDFLAGS}" \\
    -o "$OUT" ./cmd/sing-box

ACTUAL=$(sha256sum "$OUT" | awk '{{print $1}}')
EXPECTED={CORE_SHA256}
if test "$ACTUAL" != "$EXPECTED"; then
    echo "SHA-256 mismatch: $ACTUAL (expected $EXPECTED)" >&2
    exit 1
fi
echo "reproduced $OUT ($ACTUAL)"
'''
    powershell = f'''param(
    [string]$Output = "$PSScriptRoot\\..\\..\\sing-box-1.13.14-linux-arm64",
    [string]$Go = "go"
)
$ErrorActionPreference = "Stop"
$Root = (Resolve-Path "$PSScriptRoot\\..").Path
$Detected = (& $Go version).Split(" ")[2]
if ($Detected -ne "{GO_VERSION}") {{ throw "Go {GO_VERSION} is required (found $Detected)" }}
$ModCache = Join-Path ([IO.Path]::GetTempPath()) ("singbox-1.13.14-build-modcache-" + $PID)
$BuildCache = Join-Path ([IO.Path]::GetTempPath()) ("singbox-1.13.14-build-cache-" + $PID)
if ((Test-Path $ModCache) -or (Test-Path $BuildCache)) {{ throw "temporary Go cache already exists" }}
New-Item -ItemType Directory -Force -Path $ModCache,$BuildCache,(Split-Path -Parent $Output) | Out-Null
$env:GOTOOLCHAIN = "local"
$env:GOENV = "off"
$env:GOWORK = "off"
$env:GOFLAGS = ""
$env:GOMODCACHE = $ModCache
$env:GOCACHE = $BuildCache
$env:GOPROXY = "file:///" + (($Root + "\\module-proxy") -replace "\\\\", "/")
$env:GOSUMDB = "off"
$env:CGO_ENABLED = "0"
$env:GOOS = "linux"
$env:GOARCH = "arm64"
$env:GOARM64 = "v8.0"
try {{
    Push-Location (Join-Path $Root "src\\sing-box")
    try {{
        & $Go build -buildvcs=false -trimpath `
            -tags "{BUILD_TAGS}" `
            -ldflags "{LDFLAGS}" `
            -o $Output ./cmd/sing-box
        if ($LASTEXITCODE -ne 0) {{ throw "go build failed" }}
    }} finally {{ Pop-Location }}
}} finally {{
    foreach ($Cache in @($ModCache, $BuildCache)) {{
        if (Test-Path $Cache) {{
            Get-ChildItem -LiteralPath $Cache -Recurse -Force -File | ForEach-Object {{ $_.IsReadOnly = $false }}
            Remove-Item -LiteralPath $Cache -Recurse -Force
        }}
    }}
}}
$Actual = (Get-FileHash -Algorithm SHA256 $Output).Hash.ToLowerInvariant()
$Expected = "{CORE_SHA256}"
if ($Actual -ne $Expected) {{ throw "SHA-256 mismatch: $Actual (expected $Expected)" }}
Write-Host "reproduced $Output ($Actual)"
'''
    write_text(root / "build" / "build-linux-arm64.sh", shell)
    write_text(root / "build" / "build-linux-arm64.ps1", powershell)


def deterministic_tar(source: Path, output: Path) -> None:
    output.parent.mkdir(parents=True, exist_ok=True)
    root_name = source.name
    with output.open("wb") as raw:
        with gzip.GzipFile(filename="", mode="wb", fileobj=raw, mtime=0) as compressed:
            with tarfile.open(fileobj=compressed, mode="w", format=tarfile.PAX_FORMAT) as archive:
                entries = [source] + sorted(source.rglob("*"), key=lambda item: item.as_posix())
                for item in entries:
                    relative = item.relative_to(source)
                    arcname = root_name if item == source else f"{root_name}/{relative.as_posix()}"
                    info = archive.gettarinfo(str(item), arcname=arcname)
                    info.uid = info.gid = 0
                    info.uname = info.gname = "root"
                    info.mtime = 0
                    if info.isdir():
                        info.mode = 0o755
                        archive.addfile(info)
                    elif info.isfile():
                        info.mode = 0o755 if item.suffix in {".sh", ".ps1"} else 0o644
                        with item.open("rb") as data:
                            archive.addfile(info, data)
                    else:
                        raise RuntimeError(f"unsupported source bundle entry: {item}")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--go", required=True, type=Path)
    parser.add_argument("--binary", required=True, type=Path)
    parser.add_argument("--source", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--archive", required=True, type=Path)
    parser.add_argument("--plugin-licenses", required=True, type=Path)
    args = parser.parse_args()
    go = args.go.resolve()
    binary = args.binary.resolve()
    source = args.source.resolve()
    output = args.output.resolve()
    archive = args.archive.resolve()
    plugin_licenses = args.plugin_licenses.resolve()
    if output.name != "sing-box-1.13.14-corresponding-source":
        raise RuntimeError("refusing to replace an unexpectedly named output directory")
    metadata = validate_binary_metadata(go, binary, source)

    work_parent = output.parent
    work_parent.mkdir(parents=True, exist_ok=True)
    temporary = Path(tempfile.mkdtemp(prefix="sing-box-source-", dir=work_parent))
    module_cache = temporary / ".download-cache"
    bundle = temporary / output.name
    core_license_root = plugin_licenses / "core-dependencies"
    license_stage = temporary / ".plugin-core-dependencies"
    try:
        (bundle / "metadata").mkdir(parents=True)
        export_main_source(source, bundle / "src" / "sing-box")
        go_root = go.parent.parent
        (bundle / "go-toolchain").mkdir(parents=True)
        for name in ("LICENSE", "PATENTS", "VERSION"):
            shutil.copy2(go_root / name, bundle / "go-toolchain" / name)

        exact_metadata = json.loads(run([str(go), "version", "-m", "-json", str(binary)]))
        dump_json(bundle / "metadata" / "go-version-m.json", exact_metadata)
        env = os.environ.copy()
        env["GOMODCACHE"] = str(module_cache)
        env["GOTOOLCHAIN"] = "local"
        modules: list[dict[str, Any]] = []
        missing: list[str] = []

        main_legal = copy_legal_set(
            bundle / "src" / "sing-box",
            license_stage / "001-sing-box",
            f"Module: {CORE_MODULE}\nVersion: v{CORE_VERSION}\nCommit: {CORE_COMMIT}\n"
            f"Source: https://github.com/SagerNet/sing-box/tree/{CORE_COMMIT}\n",
        )
        copy_legal_set(
            bundle / "go-toolchain",
            license_stage / "000-go-1.26.5",
            f"Toolchain: Go\nVersion: {GO_VERSION}\n"
            "Source: https://go.dev/dl/\n",
        )
        if not main_legal:
            missing.append(f"{CORE_MODULE}@v{CORE_VERSION}")

        deps = sorted(metadata["Deps"], key=lambda item: (item["Path"], item["Version"]))
        for index, dep in enumerate(deps, start=2):
            module = dep["Path"]
            version = dep["Version"]
            print(f"[{index - 1}/{len(deps)}] downloading {module}@{version}", flush=True)
            downloaded = json.loads(
                run([str(go), "mod", "download", "-json", f"{module}@{version}"], env=env)
            )
            if downloaded.get("Error"):
                raise RuntimeError(f"download failed for {module}@{version}: {downloaded['Error']}")
            if downloaded.get("Sum") != dep["Sum"]:
                raise RuntimeError(
                    f"Go checksum mismatch for {module}@{version}: "
                    f"{downloaded.get('Sum')} != {dep['Sum']}"
                )
            zip_path = Path(downloaded["Zip"])
            module_id = f"{index:03d}-{safe_component(module)}@{safe_component(version)}"
            module_source = bundle / "modules" / module_id
            extract_module_zip(zip_path, module, version, module_source)

            proxy_dir = bundle / "module-proxy" / Path(*escape_module(module).split("/")) / "@v"
            proxy_dir.mkdir(parents=True, exist_ok=True)
            escaped_version = escape_module(version)
            for source_key, extension in (("Info", ".info"), ("GoMod", ".mod"), ("Zip", ".zip")):
                shutil.copy2(downloaded[source_key], proxy_dir / f"{escaped_version}{extension}")
            write_text(proxy_dir / "list", version + "\n")

            legal = copy_legal_set(
                module_source,
                license_stage / module_id,
                f"Module: {module}\nVersion: {version}\nGo sum: {dep['Sum']}\n"
                f"Source directory: modules/{module_id}\n"
                f"Source proxy: https://proxy.golang.org/{escape_module(module)}/@v/"
                f"{escape_module(version)}.zip\n",
            )
            if not legal:
                missing.append(f"{module}@{version}")
            modules.append({
                "path": module,
                "version": version,
                "go_sum": dep["Sum"],
                "go_mod_sum": downloaded.get("GoModSum"),
                "source_directory": f"modules/{module_id}",
                "proxy_zip_sha256": sha256_file(zip_path),
                "license_files": legal,
            })

        binary_info = {
            "name": "sing-box",
            "version": CORE_VERSION,
            "source_module": CORE_MODULE,
            "source_commit": CORE_COMMIT,
            "binary_sha256": CORE_SHA256,
            "binary_size": binary.stat().st_size,
            "go_version": GO_VERSION,
            "build": {
                "environment": {
                    "CGO_ENABLED": "0", "GOOS": "linux", "GOARCH": "arm64",
                    "GOARM64": "v8.0", "GOTOOLCHAIN": "local",
                },
                "flags": ["-buildvcs=false", "-trimpath", "-tags", BUILD_TAGS,
                          "-ldflags", LDFLAGS],
                "package": "./cmd/sing-box",
            },
            "linked_module_count": len(modules),
            "linked_modules": modules,
        }
        dump_json(bundle / "metadata" / "dependencies.lock.json", binary_info)

        with (bundle / "metadata" / "dependencies.csv").open(
            "w", encoding="utf-8", newline=""
        ) as stream:
            writer = csv.writer(stream, lineterminator="\n")
            writer.writerow(["module", "version", "go_sum", "source_directory", "zip_sha256"])
            for item in modules:
                writer.writerow([item["path"], item["version"], item["go_sum"],
                                 item["source_directory"], item["proxy_zip_sha256"]])

        root_ref = f"pkg:golang/{quote(CORE_MODULE, safe='/')}@v{CORE_VERSION}"
        components = []
        for item in modules:
            purl = f"pkg:golang/{quote(item['path'], safe='/')}@{quote(item['version'], safe='.+-')}"
            components.append({
                "type": "library",
                "bom-ref": purl,
                "group": item["path"].rsplit("/", 1)[0] if "/" in item["path"] else "",
                "name": item["path"].rsplit("/", 1)[-1],
                "version": item["version"],
                "purl": purl,
                "hashes": [{"alg": "SHA-256", "content": item["proxy_zip_sha256"]}],
                "licenses": [{"license": {"name": "See bundled legal files"}}],
                "properties": [
                    {"name": "golang:module:path", "value": item["path"]},
                    {"name": "golang:module:h1", "value": item["go_sum"]},
                ],
            })
        sbom = {
            "bomFormat": "CycloneDX",
            "specVersion": "1.5",
            "serialNumber": "urn:uuid:0904ab52-e020-513e-96f0-9fa4bd472416",
            "version": 1,
            "metadata": {"component": {
                "type": "application", "bom-ref": root_ref, "name": "sing-box",
                "version": CORE_VERSION, "purl": root_ref,
                "hashes": [{"alg": "SHA-256", "content": CORE_SHA256}],
            }},
            "components": components,
            "dependencies": [{"ref": root_ref, "dependsOn": [c["bom-ref"] for c in components]}],
        }
        dump_json(bundle / "metadata" / "sbom.cdx.json", sbom)
        write_text(
            bundle / "metadata" / "MISSING-LICENSES.txt",
            ("No missing top-level module legal files were detected.\n" if not missing else
             "No LICENSE/COPYING/NOTICE-like file was present in these canonical module archives:\n"
             + "".join(f"- {item}\n" for item in missing)),
        )
        build_scripts(bundle)
        write_text(
            bundle / "README.md",
            f"""# sing-box v{CORE_VERSION} corresponding source

This bundle corresponds to the statically linked Linux ARM64 core with SHA-256
`{CORE_SHA256}`. The linked set was extracted from the actual binary with
`go version -m -json`: {len(modules)} versioned modules, with no replacements.

Contents:

- `src/sing-box/`: exact Git tree at the pinned release commit.
- `modules/`: complete, inspectable source of every linked Go module.
- `module-proxy/`: canonical `.info`, `.mod`, and `.zip` files for offline builds.
- `go-toolchain/`: Go 1.26.5 LICENSE, PATENTS, and VERSION.
- `metadata/`: binary build info, exact dependencies, checksums, licenses report, and CycloneDX SBOM.
- `build/`: Linux shell and Windows PowerShell reproducible-build scripts.

## Rebuild

Install the official `{GO_VERSION}` toolchain. No C compiler or network is needed.
On Linux run `./build/build-linux-arm64.sh`; on Windows run
`powershell -ExecutionPolicy Bypass -File build/build-linux-arm64.ps1`. Both scripts
use only this bundle's file-based module proxy and reject a non-matching SHA-256.

The module source and proxy ZIP are intentionally both retained: the former is easy
to inspect and modify, while the latter lets Go verify the original `go.sum` hashes.
""",
        )

        manifest_lines = []
        for item in sorted(path for path in bundle.rglob("*") if path.is_file()):
            manifest_lines.append(f"{sha256_file(item)}  {item.relative_to(bundle).as_posix()}")
        write_text(bundle / "metadata" / "SHA256SUMS", "\n".join(manifest_lines) + "\n")

        if output.exists():
            remove_tree(output)
        shutil.move(str(bundle), output)
        if core_license_root.exists():
            remove_tree(core_license_root)
        shutil.move(str(license_stage), core_license_root)
        shutil.copy2(go_root / "LICENSE", plugin_licenses / "LICENSE-Go-1.26.5")
        shutil.copy2(go_root / "PATENTS", plugin_licenses / "PATENTS-Go-1.26.5")
        write_aggregate_licenses(
            core_license_root,
            plugin_licenses / "LICENSES-core-dependencies.txt",
        )
        deterministic_tar(output, archive)
        archive_hash = sha256_file(archive)
        shutil.copy2(
            output / "metadata" / "sbom.cdx.json",
            plugin_licenses / "SBOM-sing-box-core.cdx.json",
        )
        shutil.copy2(
            output / "metadata" / "dependencies.csv",
            plugin_licenses / "DEPENDENCIES-sing-box-core.csv",
        )
        write_text(
            plugin_licenses / "BUILDINFO-sing-box-core.txt",
            f"""sing-box core version: {CORE_VERSION}
sing-box source commit: {CORE_COMMIT}
core binary size: {binary.stat().st_size}
core binary SHA-256: {CORE_SHA256}
Go toolchain: {GO_VERSION}
CGO_ENABLED: 0
GOOS/GOARCH/GOARM64: linux/arm64/v8.0
build tags: {BUILD_TAGS}
ldflags: {LDFLAGS}
linked Go modules: {len(modules)}
module replacements: none
corresponding source archive: {archive.name}
corresponding source SHA-256: {archive_hash}
""",
        )
        write_text(
            plugin_licenses / "CORRESPONDING_SOURCE.txt",
            f"""The complete corresponding source for the bundled sing-box core is delivered alongside this package as:

  {archive.name}

Archive SHA-256:
  {archive_hash}

Bundled core SHA-256:
  {CORE_SHA256}

Upstream release and exact source commit:
  https://github.com/SagerNet/sing-box/releases/tag/v{CORE_VERSION}
  {CORE_COMMIT}

The archive contains the exact sing-box Git tree, complete source archives and extracted trees for all {len(modules)} modules reported by `go version -m -json`, an offline Go module proxy, Go {GO_VERSION[2:]} LICENSE/PATENTS, build scripts, checksums, dependency lock data, and a CycloneDX SBOM. The build scripts reproduce the bundled binary byte for byte without network access.

The source of the bundled singbox-sub helper is in tools/subconv/ in the project source archive delivered alongside the package.
""",
        )
        print(json.dumps({
            "output": str(output),
            "archive": str(archive),
            "archive_sha256": archive_hash,
            "archive_size": archive.stat().st_size,
            "linked_modules": len(modules),
            "missing_licenses": missing,
        }, indent=2))
    finally:
        if temporary.exists():
            remove_tree(temporary)
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (RuntimeError, OSError, ValueError, json.JSONDecodeError, zipfile.BadZipFile) as error:
        print(f"error: {error}", file=sys.stderr)
        raise SystemExit(1)
