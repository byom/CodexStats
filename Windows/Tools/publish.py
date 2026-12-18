"""Build and verify Codex Stats for Windows (Python 3.9+, .NET 10 SDK).

Run python3 Windows/Tools/publish.py from any platform, or pass --verify-only
to check existing ZIPs without an SDK. Each archive extracts to its own folder.
"""
import argparse
import hashlib
import json
from pathlib import Path
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory
import xml.etree.ElementTree as ET
from zipfile import BadZipFile, ZIP_DEFLATED, ZipFile
import zlib

WINDOWS = Path(__file__).resolve().parents[1]
ROOT = WINDOWS.parent
PROJECT = WINDOWS / "Desktop/CodexStats.Desktop.csproj"
VERSION = ET.parse(PROJECT).findtext("./PropertyGroup/Version")
MACHINES = {"x64": 0x8664, "arm64": 0xAA64}
EXE = "CodexStats.exe"
NOTICES = "THIRD-PARTY-NOTICES.txt"
DOCUMENTS = [WINDOWS / "Tools/Test-Windows.ps1", ROOT / "Docs/使用指南.html", WINDOWS / "Desktop/Assets/Lucide-LICENSE.txt"]
# .NET apphost bundle marker, immediately after the Int64 manifest offset.
# https://github.com/dotnet/runtime/tree/v10.0.0/src/installer/managed/Microsoft.NET.HostModel/Bundle
MARKER = bytes.fromhex("8b1202b96a612038727b930214d7a03213f5b9e6efae3318ee3b2dce24b36aae")
NATIVE = {"av_libglesv2.dll", "e_sqlite3.dll", "libHarfBuzzSharp.dll", "libSkiaSharp.dll"}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def archive_name(arch):
    return f"Codex-Stats-{VERSION.removesuffix('.0')}-Windows-{arch}.zip"


def check_pe(data, arch, *, gui=False):
    require(data[:2] == b"MZ", "Missing DOS header")
    pe, = struct.unpack_from("<I", data, 0x3C)
    signature, machine = struct.unpack_from("<4sH", data, pe)
    require(signature == b"PE\0\0" and machine == MACHINES[arch], f"Expected {arch} PE")
    require(struct.unpack_from("<H", data, pe + 24)[0] == 0x20B, "Expected PE32+")
    if gui:
        require(struct.unpack_from("<H", data, pe + 24 + 68)[0] == 2, "Expected Windows GUI subsystem")


def bundle_string(data, pos):
    # BinaryWriter strings have a 7-bit encoded UTF-8 byte count.
    length = 0
    for shift in range(0, 35, 7):
        byte = data[pos]
        pos += 1
        length |= (byte & 127) << shift
        if byte < 128:
            return data[pos:pos + length].decode("utf-8"), pos + length
    raise ValueError("Invalid bundle string")


def check_bundle(data, arch, notices):
    check_pe(data, arch, gui=True)
    marker = data.find(MARKER)
    require(marker >= 8, "Missing .NET single-file marker")
    header, = struct.unpack_from("<Q", data, marker - 8)
    major, minor, count = struct.unpack_from("<III", data, header)
    require((major, minor) == (6, 0), "Unexpected .NET bundle format")
    _, pos = bundle_string(data, header + 12)
    pos += 40  # deps and runtime config locations, bundle flags
    entries = {}
    for _ in range(count):
        start, size, compressed, kind = struct.unpack_from("<QQQB", data, pos)
        name, pos = bundle_string(data, pos + 25)
        require(start + (compressed or size) <= header and name not in entries,
                f"Invalid bundle entry {name}")
        entries[name] = (start, size, compressed, kind)

    def read(name):
        start, size, compressed, _ = entries[name]
        chunk = data[start:start + (compressed or size)]
        raw = zlib.decompress(chunk, -15) if compressed else chunk
        require(len(raw) == size, f"Truncated {name}")
        return raw

    for name in ("CodexStats.dll", "CodexStats.Core.dll", "Avalonia.Win32.dll", "System.Private.CoreLib.dll"):
        require(name in entries, f"Missing {name}")
    pricing = (ROOT / "Sources/StatsCore/Resources/pricing-v1.json").read_bytes().replace(b"\r\n", b"\n")
    require(pricing in read("CodexStats.Core.dll").replace(b"\r\n", b"\n"), "Missing or stale pricing snapshot")
    require(entries["System.Private.CoreLib.dll"][2], "Single-file compression is disabled")
    native = {name for name, entry in entries.items() if entry[3] == 2}
    require(NATIVE <= native, f"Missing native dependencies {NATIVE - native}")
    for name in sorted(native):
        check_pe(read(name), arch)
    options = json.loads(read("CodexStats.runtimeconfig.json"))["runtimeOptions"]
    frameworks = {item["name"]: item["version"] for item in options.get("includedFrameworks", [])}
    require(options["tfm"] == "net10.0" and "Microsoft.NETCore.App" in frameworks,
            "Expected a self-contained .NET 10 runtime")
    runtime = frameworks["Microsoft.NETCore.App"]
    require(f"Microsoft.NETCore.App.Runtime.win-{arch} {runtime}" in notices,
            f"Missing .NET {runtime} notice for {arch}")
    deps = json.loads(read("CodexStats.deps.json"))
    target = deps["runtimeTarget"]["name"]
    require(target.endswith("/win-" + arch) and f"CodexStats/{VERSION}" in deps["targets"][target],
            "Wrong target architecture or project version")


def verify(path, arch):
    require(path.name == archive_name(arch), "Unexpected archive name")
    prefix = path.stem + "/"
    expected = {prefix + name for name in [EXE, NOTICES, *(doc.name for doc in DOCUMENTS)]}
    with ZipFile(path) as archive:
        require(sorted(archive.namelist()) == sorted(expected), "Unexpected ZIP contents")
        # Reading every entry in full also checks every CRC.
        for doc in DOCUMENTS:
            member = archive.getinfo(prefix + doc.name)
            if not doc.name.isascii():
                require(member.flag_bits & 0x800, "Guide filename must be UTF-8")
            # A Windows checkout may use CRLF for the same text.
            content = archive.read(member).replace(b"\r\n", b"\n")
            require(content and content == doc.read_bytes().replace(b"\r\n", b"\n"), f"Stale {doc.name}")
        notices = archive.read(prefix + NOTICES).decode("utf-8-sig")
        require("The MIT License" in notices and "Apache License" in notices, "Incomplete licenses")
        check_bundle(archive.read(prefix + EXE), arch, notices)
    print(f"{path.name} | GUI, .NET 10, native DLLs, CRC OK | SHA256 {hashlib.sha256(path.read_bytes()).hexdigest()}")


def publish(stage):
    # Select a stable 10.x SDK even if the system default is newer. Keep all
    # generated files, including obj and bin, out of the developer's projects.
    (stage / "global.json").write_text(json.dumps({"sdk": {
        "version": "10.0.100", "rollForward": "latestFeature", "allowPrerelease": False
    }}), encoding="utf-8")
    artifacts = stage / "artifacts"
    settings = [
        "--artifacts-path", artifacts,
        "-p:PublishSingleFile=true", "-p:EnableCompressionInSingleFile=true",
        "-p:IncludeNativeLibrariesForSelfExtract=true", "-p:PublishTrimmed=false",
        # Otherwise single-file analysis implicitly adds ILLink to the locked graph.
        "-p:EnableSingleFileAnalyzer=false", "-p:DebugType=none", "-p:DebugSymbols=false",
    ]

    def run(*cmd):
        subprocess.run(cmd, check=True, cwd=stage)

    run("dotnet", "--version")
    run("dotnet", "restore", PROJECT, "--locked-mode", "-p:Configuration=Release", *settings)
    # Runtimes are selected by the installed SDK patch level. Generate notices
    # for those exact packs without changing the checked-in reference file.
    run(sys.executable, WINDOWS / "Tools/notices.py", "--assets",
        artifacts / "obj" / PROJECT.stem / "project.assets.json", "--output", stage / NOTICES)
    for arch in MACHINES:
        output = stage / arch
        run("dotnet", "publish", PROJECT, "--no-restore", "-c", "Release", "-r", "win-" + arch,
            "--self-contained", "true", "-o", output, *settings)
        require([p for p in output.rglob("*") if p.is_file()] == [output / EXE],
                f"Expected only {EXE} in {output}")
        path = stage / archive_name(arch)
        with ZipFile(path, "w", compression=ZIP_DEFLATED) as archive:
            for source in [output / EXE, *DOCUMENTS, stage / NOTICES]:
                archive.write(source, path.stem + "/" + source.name)
        verify(path, arch)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--verify-only", action="store_true", help="Check existing ZIPs in dist/")
    args = parser.parse_args()
    dist = ROOT / "dist"
    if args.verify_only:
        for arch in MACHINES:
            verify(dist / archive_name(arch), arch)
        return
    # NuGet's --locked-mode still creates a missing lock file on first restore.
    for item in [*DOCUMENTS, WINDOWS / "Core/packages.lock.json", PROJECT.with_name("packages.lock.json")]:
        require(item.is_file() and item.stat().st_size, f"Missing {item}")
    scratch = ROOT / ".build"
    scratch.mkdir(exist_ok=True)
    with TemporaryDirectory(prefix="win-", dir=scratch) as folder:
        stage = Path(folder)
        publish(stage)
        # Replace releases only after both packages have passed verification.
        dist.mkdir(exist_ok=True)
        for arch in MACHINES:
            name = archive_name(arch)
            (stage / name).replace(dist / name)
            print(dist / name)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, BadZipFile, subprocess.CalledProcessError,
            struct.error, zlib.error, IndexError, KeyError) as exc:
        sys.exit(f"Windows packaging failed: {exc}")
