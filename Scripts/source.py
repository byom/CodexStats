"""Build a source-only ZIP without requiring Git or packaging local reports."""
from pathlib import Path
from zipfile import ZipFile, ZIP_DEFLATED
from tempfile import TemporaryDirectory
import hashlib
import plistlib
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
DIST = ROOT / "dist"
VERSION = plistlib.loads((ROOT / "Resources/Info.plist").read_bytes())["CFBundleShortVersionString"]
PREFIX = "Codex-Stats-" + VERSION.removesuffix(".0")
INCLUDE = (
    ".gitignore", "LICENSE", "Package.swift", "README.md", "Docs/使用指南.html",
    "Resources/Info.plist", "Resources/Zstd-LICENSE.txt",
    "Scripts/*.swift", "Scripts/*.sh", "Scripts/*.py", "Scripts/guide.template.html",
    "Sources/*/*.swift", "Sources/StatsCore/Resources/pricing-v1.json", "Windows/Tools/*.ps1", "Sources/CLogStream/*.c", "Sources/CLogStream/include/*.h",
    "Tests/StatsCoreTests/*.swift", "Tests/Fixtures/WindowsCodex/*.ndjson",
    "Tests/Fixtures/WindowsCodex/expected.txt", "Tests/Fixtures/pricing-v1.json",
    "Windows/CodexStats.slnx", "Windows/*/*.csproj", "Windows/*/packages.lock.json", "Windows/*/*.cs",
    "Windows/Desktop/Views/*.cs", "Windows/Desktop/Assets/Icons.json",
    "Windows/Desktop/Assets/App.ico", "Windows/Desktop/Assets/Lucide-LICENSE.txt",
    "Windows/Desktop/app.manifest", "Windows/build.ps1", "Windows/Tools/*.py",
    "Windows/Tools/notices.apache-2.0.txt", "Windows/Notices/THIRD-PARTY-NOTICES.txt",
)


def main():
    version = ET.parse(ROOT / "Windows/Desktop/CodexStats.Desktop.csproj").findtext("./PropertyGroup/Version")
    if version != VERSION:
        raise ValueError("Different Windows and macOS versions")
    paths = set()
    for pattern in INCLUDE:
        matches = list(ROOT.glob(pattern))
        if not matches:
            raise ValueError(f"Missing source: {pattern}")
        for path in matches:
            if not path.is_file() or path.resolve() != path:
                raise ValueError(f"Expected a regular project file: {path}")
            paths.add(path)
    DIST.mkdir(exist_ok=True)
    with TemporaryDirectory(dir=DIST) as folder:
        path = Path(folder) / (PREFIX + "-Source.zip")
        with ZipFile(path, "w", compression=ZIP_DEFLATED, compresslevel=9) as archive:
            for source in sorted(paths):
                archive.write(source, "CodexStats/" + source.relative_to(ROOT).as_posix())
        with ZipFile(path) as archive:
            if archive.testzip() or len(archive.namelist()) != len(paths):
                raise ValueError("Invalid source archive")
            for source in paths:
                member = "CodexStats/" + source.relative_to(ROOT).as_posix()
                if archive.read(member) != source.read_bytes():
                    raise ValueError(f"Source changed while packaging: {member}")
        path.replace(DIST / path.name)
        print(f"{path.name} | {len(paths)} source files | verified")
    releases = sorted(DIST.glob(PREFIX + "-*.zip"))
    checksums = "".join(f"{hashlib.sha256(item.read_bytes()).hexdigest()}  {item.name}\n" for item in releases)
    (DIST / (PREFIX + "-SHA256SUMS.txt")).write_text(checksums, encoding="utf-8")
    print(checksums, end="")


if __name__ == "__main__":
    main()
