"""Modex stable release conventions, shared by local builds and GitHub Actions."""
import hashlib
import os
from pathlib import Path
import plistlib
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
OUT = Path(os.environ.get("MODEX_DIST", ROOT / "dist" / "release")).resolve()
REPO = "GHSaiMo/codex-mobile"
BASE = f"https://github.com/{REPO}"
HOSTS = ("darwin-arm64", "darwin-amd64", "windows-amd64")
VERSION_RE = r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)"


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def read(*args):
    return subprocess.check_output(args, cwd=ROOT, text=True).strip()


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def field(text, key):
    matches = re.findall(rf'^\s*{key}\s*=\s*"?([0-9.]+)"?\s*$', text, re.M)
    require(len(matches) == 1, f"Missing or ambiguous {key}")
    return matches[0]


def gateway_name(host):
    return f"modex-{host}" + (".zip" if host.startswith("windows") else ".tar.gz")


def read_ios_version_xcconfig(ref=None):
    for rel in ("ios/Base.xcconfig", "ios/App.xcconfig"):
        if ref is None:
            path = ROOT / rel
            if path.is_file():
                text = path.read_text()
                if re.search(r"^\s*MARKETING_VERSION\s*=", text, re.M):
                    return text
        else:
            proc = subprocess.run(
                ["git", "show", f"{ref}:{rel}"], cwd=ROOT, text=True, capture_output=True
            )
            if proc.returncode == 0 and re.search(r"^\s*MARKETING_VERSION\s*=", proc.stdout, re.M):
                return proc.stdout
    raise SystemExit("Missing MARKETING_VERSION in ios/Base.xcconfig or ios/App.xcconfig")


xcconfig = read_ios_version_xcconfig()
VERSION = field(xcconfig, "MARKETING_VERSION")
BUILD = field(xcconfig, "CURRENT_PROJECT_VERSION")
require(re.fullmatch(VERSION_RE, VERSION), "Expected a stable version X.Y.Z")
require(re.fullmatch(r"[1-9][0-9]*", BUILD) and int(BUILD) <= 2100000000, "Invalid build number")
TAG = "v" + VERSION
APK = f"Modex-{TAG}.apk"
IPA = f"Modex-{TAG}-unsigned.ipa"
PACKAGES = sorted([APK, IPA, *map(gateway_name, HOSTS)])
ASSETS = sorted([*PACKAGES, "checksums.txt", "install.md"])


def check_versions():
    for target_cfg in ("ios/App.xcconfig", "ios/ShareExtension.xcconfig"):
        p = ROOT / target_cfg
        if p.is_file() and (ROOT / "ios/Base.xcconfig").is_file():
            txt = p.read_text()
            require(
                not re.search(r"^\s*(?:MARKETING_VERSION|CURRENT_PROJECT_VERSION)\s*=", txt, re.M),
                f"{target_cfg} must inherit MARKETING_VERSION/CURRENT_PROJECT_VERSION from ios/Base.xcconfig",
            )
    gradle = (ROOT / "android/app/build.gradle.kts").read_text()
    mac = plistlib.loads((ROOT / "host/macos/Info.plist").read_bytes())
    gateway_main = (ROOT / "host/cmd/cmgateway/main.go").read_text()
    gateway_matches = re.findall(r'^\s*var\s+gatewayVersion\s*=\s*"([0-9.]+)"\s*$', gateway_main, re.M)
    require(len(gateway_matches) == 1 and gateway_matches[0] == VERSION,
            "Gateway version in host/cmd/cmgateway/main.go must match release version")
    require(field(gradle, "versionName") == mac["CFBundleShortVersionString"] == VERSION,
            "Android, iOS and macOS versions must match")
    require(field(gradle, "versionCode") == mac["CFBundleVersion"] == BUILD,
            "Android, iOS and macOS build numbers must match")
    if os.environ.get("GITHUB_REF_TYPE") == "tag":
        require(os.environ["GITHUB_REF_NAME"] == TAG, f"Expected tag {TAG}")
    print(f"Modex {TAG} ({BUILD})")


def check_tag():
    """Only publish a reviewed main-line commit, never a branch or an older release."""
    check_versions()
    require(read("git", "rev-parse", f"refs/tags/{TAG}^{{commit}}") == read("git", "rev-parse", "HEAD"),
            "Tag must point to the checked-out commit")
    subprocess.run(["git", "merge-base", "--is-ancestor", "HEAD", "origin/main"], cwd=ROOT, check=True)
    older = [t for t in read("git", "tag", "--list", "v*").splitlines()
             if t != TAG and re.fullmatch("v" + VERSION_RE, t)]
    if older:
        def semver(tag):
            return tuple(map(int, tag[1:].split(".")))

        last = max(older, key=semver)
        require(semver(TAG) > semver(last), f"Release must be newer than {last}")
        previous = read_ios_version_xcconfig(last)
        require(int(BUILD) > int(field(previous, "CURRENT_PROJECT_VERSION")),
                f"Increment the build number since {last}")


if __name__ == "__main__":
    if os.environ.get("GITHUB_REF_TYPE") == "tag":
        check_tag()
    else:
        check_versions()
