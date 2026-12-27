"""Validate staged public artifacts. Never execute a binary from an archive."""
import os
from pathlib import Path
import plistlib
import re
import tarfile
import zipfile

from common import (APK, ASSETS, BUILD, HERE, HOSTS, IPA, OUT, PACKAGES, ROOT,
                    TAG, VERSION, check_versions, gateway_name, read, require, sha256)


def check_apk(apk):
    tools = Path(os.environ["ANDROID_HOME"]) / "build-tools/36.0.0"
    read(tools / "zipalign", "-c", "-P", "16", "4", apk)
    info = read(tools / "aapt", "dump", "badging", apk)
    require(info.startswith(f"package: name='page.modex.app' versionCode='{BUILD}' versionName='{VERSION}'")
            and "application-debuggable" not in info and "sdkVersion:'29'" in info,
            "Unexpected Android build, application ID or version")
    cert = (ROOT / "android/release-cert.sha256").read_text().strip()
    report = read(tools / "apksigner", "verify", "--verbose", "--print-certs", apk)
    signers = re.findall(r"^Signer #\d+ certificate SHA-256 digest: ([0-9a-f]{64})$", report, re.M)
    require(signers == [cert], "Wrong Android signing certificate")
    print(f"Verified APK certificate SHA-256 {cert}")


def check_ipa(ipa):
    prefix = "Payload/CodexMobile.app/"
    with zipfile.ZipFile(ipa) as bundle:
        files = bundle.namelist()
        require(bundle.testzip() is None and len(files) == len(set(files)) and
                all(n.startswith(prefix) and ".." not in Path(n).parts and "_CodeSignature" not in n
                    and not n.endswith(("CodeResources", ".mobileprovision", ".provisionprofile", ".p12"))
                    for n in files), "Invalid IPA contents")
        info = plistlib.loads(bundle.read(prefix + "Info.plist"))
        require(info["CFBundleIdentifier"] == "page.modex.app"
                and info["CFBundleShortVersionString"] == VERSION and info["CFBundleVersion"] == BUILD
                and info.get("ModexAppGroupIdentifier") == "group.page.modex.app"
                and info["CFBundleSupportedPlatforms"] == ["iPhoneOS"]
                and info["MinimumOSVersion"] == "17.0", "Invalid iOS build")
        binary = bundle.getinfo(prefix + info["CFBundleExecutable"])
        require((binary.external_attr >> 16) & 0o111, "Missing executable bit in IPA")
        ext_prefix = prefix + "PlugIns/ShareExtension.appex/"
        ext_info = plistlib.loads(bundle.read(ext_prefix + "Info.plist"))
        require(ext_info["CFBundleIdentifier"] == "page.modex.app.ShareExtension"
                and ext_info["CFBundleShortVersionString"] == VERSION
                and ext_info["CFBundleVersion"] == BUILD
                and ext_info.get("ModexAppGroupIdentifier") == "group.page.modex.app",
                "Invalid ShareExtension in IPA")
        ext_binary = bundle.getinfo(ext_prefix + ext_info["CFBundleExecutable"])
        require((ext_binary.external_attr >> 16) & 0o111, "Missing ShareExtension executable bit in IPA")


def check_gateway(host, commit):
    path = OUT / gateway_name(host)
    common = {"SOURCE.txt", "LICENSE", "THIRD_PARTY_NOTICES.md"}
    if host.startswith("windows"):
        expected = common | {"cmgateway.exe", "cm-desktop.exe", "modex-agent.exe",
                             "install.ps1", "start-windows.ps1"}
        with zipfile.ZipFile(path) as pkg:
            require(sorted(pkg.namelist()) == sorted(expected) and pkg.testzip() is None,
                    "Unexpected Windows package contents")
            require(b"$prebuilt = $true" in pkg.read("install.ps1"), "Wrong Windows installer")
            source = pkg.read("SOURCE.txt")
    else:
        exe = {"cmgateway", "cm-desktop", "CodexMobileGateway", "install.sh"}
        expected = common | exe | {"macos/Info.plist", "macos/local.codexmobile.gateway.plist",
                                   "AppIcon.png"}
        with tarfile.open(path, "r:gz") as pkg:
            require(sorted(pkg.getnames()) == sorted(expected) and
                    all(m.isfile() and m.mode == (0o755 if m.name in exe else 0o644) for m in pkg),
                    f"Unexpected {host} contents or permissions")
            require(b"prebuilt=true" in pkg.extractfile("install.sh").read(), "Wrong Mac installer")
            source = pkg.extractfile("SOURCE.txt").read()
    require(commit.encode() in source and f"{TAG} · {host}".encode() in source,
            f"Mismatched source for {host}")


def prepare():
    check_versions()
    names = sorted(p.name for p in OUT.iterdir())
    require(names in (PACKAGES, ASSETS), f"Missing or unexpected assets in {OUT}: {names}")
    for file in OUT.iterdir():
        require(file.is_file() and not file.is_symlink() and file.stat().st_size, f"Invalid file {file}")
    commit = read("git", "rev-parse", "HEAD")
    check_apk(OUT / APK)
    check_ipa(OUT / IPA)
    for host in HOSTS:
        check_gateway(host, commit)
    manifest = OUT / "checksums.txt"
    manifest.write_text("".join(f"{sha256(OUT / name)}  {name}\n" for name in PACKAGES))
    guide = (HERE / "install.md.in").read_text()
    guide = guide.replace("@TAG@", TAG).replace("@COMMIT@", commit).replace("@MANIFEST@", sha256(manifest))
    require(not re.search("@[A-Z]+@", guide) and guide.count(sha256(manifest)) == 2, "Invalid install guide")
    (OUT / "install.md").write_text(guide)
    print(manifest.read_text(), end="")


if __name__ == "__main__":
    prepare()
