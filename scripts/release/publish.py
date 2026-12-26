"""Publish exactly one complete, verified stable release from its existing tag."""
import json
from pathlib import Path
import subprocess
import tempfile

from common import (APK, ASSETS, BASE, BUILD, IPA, OUT, REPO, ROOT, TAG, check_tag,
                    read, require, sha256)
from verify import prepare


def notes(commit):
    base = f"{BASE}/releases/download/{TAG}"
    changelog = ROOT / f"docs/releases/{TAG}.md"
    text = changelog.read_text().strip() + "\n\n" if changelog.is_file() else ""
    return text + f"""## 下载 · Downloads

| 平台 · Platform | 文件 · Asset |
| --- | --- |
| Android 10+ | [{APK}]({base}/{APK}) · 已签名，可直接安装 · Signed APK |
| iOS 17+ | [{IPA}]({base}/{IPA}) · 需自行签名后安装 · Requires signing before installation |
| macOS · Apple silicon | [modex-darwin-arm64.tar.gz]({base}/modex-darwin-arm64.tar.gz) |
| macOS · Intel | [modex-darwin-amd64.tar.gz]({base}/modex-darwin-amd64.tar.gz) |
| Windows 10 (2004+) / Windows 11 x64 · 预览版 | [modex-windows-amd64.zip]({base}/modex-windows-amd64.zip) |

安卓正式包 `page.modex.app` 和本地预览包 `.preview` 分开安装。首次切换需要重新配对。请保留已有配对，直到确认新应用可用。

The signed Android release installs alongside local preview builds. Pair it separately. Keep the old installation until you confirm access.

## 网关 · Gateway

在已登录 Codex 桌面端的电脑上，把下面这句话发给能在本机执行命令的 AI 助手。

> 请阅读 {base}/install.md 并在这台电脑上安装 Modex 网关，设为登录后自动运行，验证已连接 Codex 共享桌面，然后在本机打开配对二维码。

> Read {base}/install.md and install Modex Gateway on this computer. Start it at sign-in, verify the shared Codex desktop connection, then show the pairing QR code locally.

网关已包含预编译程序，无需安装 Go。Mac 二进制使用临时签名，Windows 程序未签名。请在解压前核对 [SHA-256]({base}/checksums.txt)。仅在可信网络配对。

The gateway includes prebuilt binaries and per-user setup scripts. Mac binaries are ad-hoc signed. Windows binaries are unsigned. Verify the [checksums]({base}/checksums.txt) before extraction. Respect system security policy and keep pairing information private.

- Android certificate SHA-256 · `{(ROOT / "android/release-cert.sha256").read_text().strip()}`
- `checksums.txt` SHA-256 · `{sha256(OUT / "checksums.txt")}`
- [Source · Build {BUILD}]({BASE}/tree/{commit}) · [中文指南]({BASE}/blob/{TAG}/docs/GUIDE_ZH.md) · [Guide]({BASE}/blob/{TAG}/docs/GUIDE.md)
"""


def publish():
    check_tag()
    prepare()
    commit = read("git", "rev-parse", "HEAD")
    gh = ["gh", "--repo", REPO, "release"]
    existing = read("gh", "api", f"repos/{REPO}/releases", "--paginate", "--jq", ".[].tag_name")
    require(TAG not in existing.splitlines(), f"{TAG} already exists. Inspect the draft or release first.")
    subprocess.run([*gh, "create", TAG, "--verify-tag", "--draft", "--target", commit,
                    "--title", f"Modex {TAG} · Android / iOS / macOS / Windows",
                    "--notes-file", "-", *(OUT / name for name in ASSETS)],
                   input=notes(commit), text=True, check=True)
    draft = json.loads(read(*gh, "view", TAG, "--json", "assets,isDraft,tagName,databaseId"))
    require(draft["isDraft"] and draft["tagName"] == TAG, "Expected a release draft")
    expected = {name: "sha256:" + sha256(OUT / name) for name in ASSETS}
    require({a["name"]: a["digest"] for a in draft["assets"]} == expected,
            "Remote asset digests differ. The release remains a draft.")
    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run([*gh, "download", TAG, "--dir", tmp], check=True)
        require({p.name: "sha256:" + sha256(p) for p in Path(tmp).iterdir()} == expected,
                "Downloaded assets differ. The release remains a draft.")
    require(read("gh", "api", f"repos/{REPO}/commits/{TAG}", "--jq", ".sha") == commit,
            "Tag changed while preparing the release")
    result = json.loads(read("gh", "api", "--method", "PATCH",
                             f"repos/{REPO}/releases/{draft['databaseId']}",
                             "-F", "draft=false", "-f", "make_latest=true"))
    require(not result["draft"] and result["tag_name"] == TAG, "Check the resulting release")
    print(result["html_url"])


if __name__ == "__main__":
    publish()
