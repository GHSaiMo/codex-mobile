"""Build the unsigned device IPA and all gateway archives on macOS."""
import argparse
import gzip
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tarfile
import tempfile
import zipfile

from common import (BASE, BUILD, HOSTS, IPA, OUT, ROOT, TAG, VERSION, check_versions,
                    gateway_name, read, require)

HOST = ROOT / "host"


def run(*args, **kwargs):
    subprocess.run(args, check=True, **kwargs)


def verify_and_strip_ios_binary(binary, tmp):
    require(read("lipo", "-archs", binary) == "arm64" and
            re.search(r"\bplatform IOS\b", read("xcrun", "vtool", "-show-build", binary)),
            f"Expected an arm64 iOS device build for {binary.name}")
    # A plain xcodebuild build can retain local source and DerivedData paths.
    run("xcrun", "strip", "-S", binary)
    body = binary.read_bytes()
    require(all(os.fsencode(p) not in body for p in (ROOT, tmp, Path.home())),
            f"Build paths remain in the device binary {binary.name}")
    require("LC_CODE_SIGNATURE" not in read("otool", "-l", binary),
            f"Unexpected iOS signature in {binary.name}")


def ios(tmp):
    require(not (ROOT / "ios/Local.xcconfig").exists(), "Use a clean checkout without Local.xcconfig")
    run("xcodebuild", "-quiet", "-project", ROOT / "ios/CodexMobile.xcodeproj",
        "-scheme", "CodexMobile", "-configuration", "Release", "-derivedDataPath", tmp,
        "-destination", "generic/platform=iOS", "CODE_SIGNING_ALLOWED=NO",
        "CODE_SIGNING_REQUIRED=NO", "CODE_SIGN_IDENTITY=", "DEVELOPMENT_TEAM=",
        "MODEX_BASE_BUNDLE_ID=page.modex.app", "build")
    app = tmp / "Build/Products/Release-iphoneos/CodexMobile.app"
    info = plistlib.loads((app / "Info.plist").read_bytes())
    require((info["CFBundleIdentifier"], info["CFBundleShortVersionString"], info["CFBundleVersion"],
             info.get("ModexAppGroupIdentifier"))
            == ("page.modex.app", VERSION, BUILD, "group.page.modex.app"),
            "Wrong IPA identity, app group, or version")
    verify_and_strip_ios_binary(app / info["CFBundleExecutable"], tmp)

    ext = app / "PlugIns/ShareExtension.appex"
    ext_info = plistlib.loads((ext / "Info.plist").read_bytes())
    require((ext_info["CFBundleIdentifier"], ext_info["CFBundleShortVersionString"],
             ext_info["CFBundleVersion"], ext_info.get("ModexAppGroupIdentifier"))
            == ("page.modex.app.ShareExtension", VERSION, BUILD, "group.page.modex.app"),
            "Wrong ShareExtension identity, app group, or version")
    verify_and_strip_ios_binary(ext / ext_info["CFBundleExecutable"], tmp)

    with zipfile.ZipFile(OUT / IPA, "w", zipfile.ZIP_DEFLATED) as archive:
        for file in sorted(app.rglob("*")):
            require(not file.is_symlink() and file.name not in ("_CodeSignature", "CodeResources")
                    and file.suffix not in (".mobileprovision", ".provisionprofile", ".p12"),
                    f"Unexpected iOS bundle member {file.name}")
            if file.is_file():
                member = zipfile.ZipInfo.from_file(file, str("Payload" / file.relative_to(app.parent)))
                member.external_attr = (0o100755 if os.access(file, os.X_OK) else 0o100644) << 16
                archive.writestr(member, file.read_bytes(), zipfile.ZIP_DEFLATED)


def installer(source, target, old, new):
    body = (HOST / source).read_text()
    require(body.count(old) == 1, f"Missing prebuilt switch in {source}")
    target.write_text(body.replace(old, new))


def gateway(tmp, target):
    platform, arch = target.split("-")
    windows = platform == "windows"
    env = dict(os.environ, GOOS=platform, GOARCH=arch, CGO_ENABLED="0")
    stage = tmp / target
    stage.mkdir()
    commands = {"cmgateway": "cmgateway", "cm-desktop": "desktop"}
    if windows:
        commands["modex-agent"] = "modex-agent"
        installer("install-windows.ps1", stage / "install.ps1", "$prebuilt = $false", "$prebuilt = $true")
        shutil.copyfile(HOST / "start-windows.ps1", stage / "start-windows.ps1")
    else:
        commands["CodexMobileGateway"] = "panel"
        installer("install-macos.sh", stage / "install.sh", "prebuilt=false", "prebuilt=true")
        run("bash", "-n", stage / "install.sh")
        (stage / "macos").mkdir()
        for name in ("Info.plist", "local.codexmobile.gateway.plist"):
            shutil.copyfile(HOST / "macos" / name, stage / "macos" / name)
        shutil.copyfile(ROOT / "ios/CodexMobile/Assets.xcassets/AppIcon.appiconset/AppIcon.png",
                        stage / "AppIcon.png")
    for name, cmd in commands.items():
        binary = stage / (name + (".exe" if windows else ""))
        flags = "-s -w" + (" -H=windowsgui" if cmd == "modex-agent" else "")
        if cmd == "cmgateway":
            flags += f" -X main.gatewayVersion={VERSION}"
        run("go", "build", "-mod=readonly", "-trimpath", "-buildvcs=false",
            "-ldflags", flags, "-o", binary, "./cmd/" + cmd, cwd=HOST, env=env)
        if not windows:
            run("codesign", "--force", "--sign", "-", binary)
            run("codesign", "--verify", "--strict", binary)
            require(read("lipo", "-archs", binary) == ("x86_64" if arch == "amd64" else arch),
                    f"Wrong architecture for {name}")
        else:
            require("PE32+" in read("file", "-b", binary), "Expected an x64 executable")
    for name in ("LICENSE", "THIRD_PARTY_NOTICES.md"):
        shutil.copyfile(ROOT / name, stage / name)
    commit = read("git", "rev-parse", "HEAD")
    (stage / "SOURCE.txt").write_text(
        f"Modex {TAG} · {target}\n{BASE}/tree/{commit}\n"
        f'{read("go", "env", "GOVERSION")}, CGO_ENABLED=0, -trimpath -buildvcs=false, stripped\n')
    dest = OUT / gateway_name(target)
    timestamp = int(read("git", "show", "-s", "--format=%ct", "HEAD"))
    files = sorted(p for p in stage.rglob("*") if p.is_file())
    if windows:
        with zipfile.ZipFile(dest, "w", zipfile.ZIP_DEFLATED) as archive:
            for file in files:
                os.utime(file, (timestamp, timestamp))
                file.chmod(0o644)
                archive.write(file, file.name)
    else:
        with dest.open("wb") as raw, gzip.GzipFile(filename="", fileobj=raw, mode="wb", mtime=0) as gz:
            with tarfile.open(mode="w", fileobj=gz) as archive:
                for file in files:
                    member = tarfile.TarInfo(file.relative_to(stage).as_posix())
                    member.size = file.stat().st_size
                    member.mode = 0o755 if file.name in commands or file.name == "install.sh" else 0o644
                    member.mtime = timestamp
                    with file.open("rb") as content:
                        archive.addfile(member, content)
    print(f"Built {dest.name}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("component", choices=("ios", "gateways", "all"), default="all", nargs="?")
    args = parser.parse_args()
    check_versions()
    OUT.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as work:
        if args.component != "gateways":
            ios(Path(work))
        if args.component != "ios":
            for host in HOSTS:
                gateway(Path(work), host)
