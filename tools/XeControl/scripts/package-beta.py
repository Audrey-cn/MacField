#!/usr/bin/env python3
"""Build and verify one local XeControl Beta 1 archive on macOS."""
import argparse
import hashlib
import json
import plistlib
import stat
import subprocess
import tempfile
import zipfile
from pathlib import Path


APP = "XeControl.app"
EXECUTABLE = "MacOS/XeControl"
FILES = {
    "Info.plist", EXECUTABLE, "_CodeSignature/CodeResources",
    "Resources/Assets.car", "Resources/AppIcon.icns", "Resources/Studio.metallib",
    "Resources/Metadata.appintents/extract.actionsdata",
    "Resources/Metadata.appintents/version.json",
}
IDENTITY = {
    "CFBundleIdentifier": "io.github.audrey-cn.XeControl.beta",
    "CFBundleExecutable": "XeControl",
    "CFBundlePackageType": "APPL",
    "CFBundleIconName": "AppIcon",
    "CFBundleIconFile": "AppIcon",
    "LSMinimumSystemVersion": "14.0",
    "CFBundleShortVersionString": "2.52.1",
    "CFBundleVersion": "139",
}


def read_file(path):
    if not stat.S_ISREG(path.lstat().st_mode):
        raise ValueError(f"Expected regular file: {path}")
    data = path.read_bytes()
    if not data:
        raise ValueError(f"Empty file: {path}")
    return data


def snapshot(app):
    expected = {Path("Contents", name) for name in FILES}
    directories = {parent for path in expected for parent in path.parents}
    if not stat.S_ISDIR(app.lstat().st_mode):
        raise ValueError(f"Expected app directory: {app}")
    files = {}
    for path in app.rglob("*"):
        relative = path.relative_to(app)
        mode = path.lstat().st_mode
        if relative in directories and stat.S_ISDIR(mode):
            continue
        if relative not in expected or not stat.S_ISREG(mode):
            raise ValueError(f"Unexpected entry: {path}")
        if relative.name == "XeControl" and not mode & stat.S_IXUSR:
            raise ValueError("XeControl is not executable")
        files[relative.relative_to("Contents").as_posix()] = read_file(path)
    if missing := FILES - files.keys():
        raise ValueError(f"Missing files: {sorted(missing)}")
    return files


def verify_signature(app):
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", "--deep", app], check=True)


def verify(app, arch):
    files = snapshot(app)
    info = plistlib.loads(files["Info.plist"])
    for key, value in IDENTITY.items():
        if info.get(key) != value:
            raise ValueError(f"Expected {key} = {value}")
    for name, magic in {"AppIcon.icns": b"icns", "Assets.car": b"BOMStore",
                        "Studio.metallib": b"MTLB"}.items():
        if not files[f"Resources/{name}"].startswith(magic):
            raise ValueError(f"Invalid {name}")
    intents = "Resources/Metadata.appintents/"
    if not json.loads(files[intents + "extract.actionsdata"]).get("actions"):
        raise ValueError("No App Intents actions")
    if not json.loads(files[intents + "version.json"]):
        raise ValueError("Missing App Intents version")
    actual = subprocess.check_output(
        ["/usr/bin/lipo", "-archs", app / "Contents" / EXECUTABLE], text=True
    ).strip()
    if actual != arch:
        raise ValueError(f"Expected {arch}, got {actual}")
    verify_signature(app)
    return info, files


def package(source, output, arch, guide):
    if source.is_symlink() or any(p.is_symlink() for p in source.iterdir()):
        raise ValueError("Symlinks in input directory")
    app = source / APP
    info, files = verify(app, arch)
    version, build = info["CFBundleShortVersionString"], info["CFBundleVersion"]
    name = f"XeControl-{version}-build{build}-Beta1-{arch}.zip"
    entries = {f"{APP}/Contents/{key}": value for key, value in files.items()}
    entries["README.md"] = read_file(guide)
    if output.resolve().is_relative_to(app.resolve()):
        raise ValueError("Output must be outside the app")
    output.mkdir(parents=True, exist_ok=True)
    target = output / name
    with tempfile.TemporaryDirectory(dir=output) as temp:
        archive = Path(temp) / name
        with zipfile.ZipFile(archive, "w") as z:
            for path, data in sorted(entries.items()):
                member = zipfile.ZipInfo(path)
                mode = 0o755 if path.endswith("/" + EXECUTABLE) else 0o644
                member.external_attr = (stat.S_IFREG | mode) << 16
                z.writestr(member, data, compress_type=zipfile.ZIP_DEFLATED)
        unpacked = Path(temp) / "unpacked"
        with zipfile.ZipFile(archive) as z:
            if sorted(z.namelist()) != sorted(entries):
                raise ValueError("Archive entries differ")
        subprocess.run(["/usr/bin/ditto", "-x", "-k", archive, unpacked], check=True)
        for path, data in entries.items():
            if read_file(unpacked / path) != data:
                raise ValueError(f"Archive mismatch: {path}")
        verify(unpacked / APP, arch)
        digest = hashlib.sha256(archive.read_bytes()).hexdigest()
        archive.replace(target)
    return target, digest


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--arch", required=True, choices=["arm64", "x86_64"])
    args = parser.parse_args()
    try:
        target, digest = package(args.input, args.output, args.arch,
                                 Path(__file__).resolve().parents[1] / "BETA.md")
    except (OSError, ValueError, subprocess.CalledProcessError, zipfile.BadZipFile) as error:
        parser.error(str(error))
    print(f"{digest}  {target}")
