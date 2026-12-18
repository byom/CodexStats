"""Regenerate the Windows third-party notices offline with Python 3.9+.

Run dotnet restore Windows/Desktop, then python3 Windows/Tools/notices.py.
Pass --check to fail when the distributed notices are out of date.
Lucide's separate license ships alongside this file.
"""
import argparse
import json
from collections import defaultdict
from pathlib import Path
import xml.etree.ElementTree as ET

WINDOWS = Path(__file__).resolve().parents[1]
ASSETS = WINDOWS / "Desktop/obj/project.assets.json"
OUTPUT = WINDOWS / "Notices/THIRD-PARTY-NOTICES.txt"
RIDS = ("win-arm64", "win-x64")

# Some NuGet MIT declarations omit the copyright lines in the source license.
# See AvaloniaUI/Avalonia licence.md, tmds/Tmds.DBus COPYING and
# oleg-st/ZstdSharp LICENSE at the repository revisions in their .nuspec files.
ATTRIBUTIONS = {
    "Avalonia": "Copyright (c) AvaloniaUI OÜ\nAll Rights Reserved",
    "Microsoft.Data.Sqlite.Core": "Copyright (c) .NET Foundation and Contributors",
    "Tmds.DBus.Protocol": (
        "Copyright 2006 Alp Toker <alp@atoker.com>\n"
        "Copyright 2010 Other Contributors\n"
        "Copyright 2016 Tom Deseyn <tom.deseyn@gmail.com>"
    ),
    "ZstdSharp.Port": "Copyright (c) 2021 Oleg Stepanischev",
}


def read(path):
    return path.read_text(encoding="utf-8-sig").strip("\n")


def windows_packages(assets):
    """Include the runtime files for either Windows architecture and the app hosts."""
    paths = {}
    for target, packages in assets["targets"].items():
        framework, _, rid = target.partition("/")
        if rid not in RIDS:
            continue
        for key, package in packages.items():
            if package["type"] == "package" and any(
                not name.endswith("_._")
                for kind in ("runtime", "native", "resource")
                for name in package.get(kind, {})
            ):
                paths[key] = assets["libraries"][key]["path"]
        config = assets["project"]["frameworks"][framework]
        versions = {d["name"]: d["version"].strip("[]").split(",")[0]
                    for d in config.get("downloadDependencies", [])}
        for kind in ("Host", "Runtime"):
            prefix = f"Microsoft.NETCore.App.{kind}."
            name = prefix + rid
            source = name
            if name not in versions:
                # Native Windows SDKs can already include this pack, without a
                # nuspec. Use the other Windows architecture's identical notices
                # only when the installed pack matches its version.
                source = prefix + next(other for other in RIDS if other != rid)
                packs = Path(config["runtimeIdentifierGraphPath"]).parents[2] / "packs"
                if source not in versions or not (packs / name / versions[source]).is_dir():
                    raise SystemExit(f"Missing {name}. Restore both Windows architectures.")
            version = versions[source]
            paths[f"{name}/{version}"] = f"{source.lower()}/{version}"
    if not paths:
        raise SystemExit("No Windows assets. Run dotnet restore Windows/Desktop.")
    folders = [Path(path) for path in assets["packageFolders"]]
    result = {}
    for key, path in sorted(paths.items()):
        root = next((folder / path for folder in folders if (folder / path).is_dir()), None)
        if not root:
            raise SystemExit(f"Missing {key}. Run dotnet restore Windows/Desktop.")
        result[key] = root
    return result


def render(packages):
    licenses = defaultdict(list)
    notices = defaultdict(list)
    runtime = next(root for key, root in packages.items() if key.startswith("Microsoft.NETCore.App.Runtime."))
    dotnet = read(runtime / "LICENSE.TXT")
    mit = "The MIT License (MIT)\n\n" + dotnet[dotnet.index("Permission is hereby granted"):]
    for key, root in packages.items():
        name, version = key.split("/")
        metadata = ET.parse(next(root.glob("*.nuspec"))).find("./{*}metadata")
        license_tag = metadata.find("{*}license")
        files = {p.name.lower(): p for p in root.iterdir() if p.is_file()}
        if license_tag is None:
            raise SystemExit(f"Review missing license for {key}.")
        if license_tag.get("type") == "file":
            body = read(root / license_tag.text)
        elif "license.txt" in files:
            body = read(files["license.txt"])
        elif license_tag.text == "MIT":
            body = mit
        elif license_tag.text == "Apache-2.0":
            # https://www.apache.org/licenses/LICENSE-2.0.txt
            body = read(Path(__file__).with_name("notices.apache-2.0.txt"))
        else:
            raise SystemExit(f"Review license for {key}: {license_tag.text}")
        label = f"{name} {version}"
        attribution = metadata.findtext("{*}copyright") or ""
        if name in ATTRIBUTIONS:
            attribution += "\n" + ATTRIBUTIONS[name]
        licenses[body].append((label, attribution))
        if "third-party-notices.txt" in files:
            notices[read(files["third-party-notices.txt"])].append(label)

    sections = ["Codex Stats for Windows | Third-party software notices\n"
                "Licenses shared by multiple components are reproduced once."]
    for body, components in licenses.items():
        lines = [f"{name}\n{credit}" for name, credit in components]
        sections.append("\n".join(lines) + "\n\n" + body)
    if any(key.startswith("SQLitePCLRaw.lib.e_sqlite3/") for key in packages):
        sections.append("SQLite\nThe SQLite source code is in the public domain.\n"
                        "https://www.sqlite.org/copyright.html")
    if any(key.startswith("ZstdSharp.Port/") for key in packages):
        sections.append("Zstandard (ported by ZstdSharp)\n\n" +
                        read(WINDOWS.parent / "Resources/Zstd-LICENSE.txt"))
    for body, components in notices.items():
        sections.append("Additional notices supplied with\n" + "\n".join(components) + "\n\n" + body)
    result = ("\n\n" + "=" * 78 + "\n\n").join(sections)
    return "\n".join(line.rstrip() for line in result.split("\n")) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--assets", type=Path, default=ASSETS, help="Restored project.assets.json")
    parser.add_argument("--output", type=Path, default=OUTPUT, help="Notices destination")
    args = parser.parse_args()
    if not args.assets.exists():
        raise SystemExit("Run dotnet restore Windows/Desktop first.")
    packages = windows_packages(json.loads(read(args.assets)))
    content = render(packages)
    if args.check:
        if not args.output.exists() or args.output.read_text(encoding="utf-8") != content:
            raise SystemExit("Notices are out of date. Run python3 Windows/Tools/notices.py.")
    else:
        args.output.parent.mkdir(exist_ok=True)
        args.output.write_bytes(content.encode("utf-8"))
    print(f"{args.output.name} | {len(packages)} packages | {len(content.encode('utf-8'))} bytes")


if __name__ == "__main__":
    main()
