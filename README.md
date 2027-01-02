<p align="center">
  <img src="ios/CodexMobile/Assets.xcassets/AppLogo.imageset/AppLogo.png" width="112" height="112" alt="Modex cloud M" />
</p>

<h1 align="center">Modex</h1>

<p align="center">
  <strong>Start a Codex task on your computer. Continue the same turn on iPhone or Android.</strong>
</p>

<p align="center">
  <b>English</b> · <a href="README_ZH.md">简体中文</a>
  <br />
  <a href="#quick-start">Quick start</a> · <a href="docs/GUIDE.md">User guide</a> · <a href="#troubleshooting">Troubleshooting</a> · <a href="docs/PROTOCOL.md">Protocol</a> · <a href="LICENSE">MIT</a>
</p>

**Modex is the sister project of [Multigravity](https://github.com/GHSaiMo/antigravity-mobile).** Multigravity connects you to Google Antigravity. Modex brings the same familiar project list, turn navigator and model picker to **OpenAI Codex**.

Imagine you asked Codex to investigate a failing test and stepped away from your computer. On your phone you can read the live output, add “Check the timezone before changing the implementation” to the **running turn**, then review the proposed diff. When you return to your desk, the conversation is already there.

| Current build | What you need |
| --- | --- |
| iPhone | Native SwiftUI app for iOS 17+. Sign the unsigned IPA before installation or build with Xcode. Simplified Chinese interface. |
| [Android](android/README.md) | Native Kotlin and Jetpack Compose app for Android 10+ phones and tablets. Install the signed APK. Simplified Chinese interface. |
| Mac | Go gateway and a compatible, signed-in Codex desktop inside `/Applications/ChatGPT.app` |
| Windows (experimental) | Windows 10 (2004+) / Windows 11 x64 and the official `OpenAI.Codex` package. Follow the [Windows gateway guide](docs/WINDOWS.md). |
| Connection | Both devices on the same trusted private IPv4 subnet for pairing. Keep the host awake and the desktop open. |

Modex is an independent, experimental project. It has no affiliation with OpenAI. The repository retains the name `codex-mobile`. The Mac host supports LAN and Tailscale subnet routing. On Windows, the gateway starts at user sign-in, enables sharing for normal desktop launches and reconnects when the desktop restarts. The Android preview uses both gateways over a trusted LAN. Modex has no public relay.

## What you can do

| While Codex is working | In Modex |
| --- | --- |
| Follow a long task | Watch streamed replies and plan steps. Tap the turn count under the title to search the outline and jump to an earlier exchange. |
| Change direction | Steer the active turn, queue a follow-up or interrupt. The gateway checks the turn ID before steering or stopping. |
| Use a suggested follow-up on iPhone | With a compatible shared Mac desktop, tap its suggestion to fill an empty draft. Edit before sending or tap × to dismiss it for this turn. |
| Start the next task | Pick a project or an independent chat. Switch between two favorite models, or hold and slide to change reasoning effort. |
| Share a result | Hold a reply to share Markdown or a long image. Tap a linked document or image in a chat to preview or save the original. |
| Review code | Inspect patches across turns, search a Git working directory and preview source or Markdown. Approve eligible commands and file changes once. |
| Manage ongoing work | Check context and token usage, goals, budgets, schedules and background commands. Inspect skills, MCP servers, plugins and memory settings. |

Some features depend on your desktop Codex version. See the [user guide](docs/GUIDE.md) for details.

## Quick start

### Download the apps

[Latest release](https://github.com/GHSaiMo/codex-mobile/releases/latest) · [SHA-256 checksums](https://github.com/GHSaiMo/codex-mobile/releases/latest/download/checksums.txt)

- **Android** · Install `Modex-vX.Y.Z.apk`. It uses the permanent release signature and installs alongside the local `.preview` build. Pair it separately on first use.
- **iPhone** · Download `Modex-vX.Y.Z-unsigned.ipa` and sign it for your device before installing. You can also [build with Xcode](#iphone).
- **Computer** · The same release includes prebuilt gateways for Apple silicon, Intel Macs and Windows 10 (2004+) / Windows 11 x64. Verify the matching file against `checksums.txt` before installation.

### Recommended gateway setup with AI

For macOS and Windows 10 (2004+) / Windows 11 x64 (preview). Sign in to the official Codex desktop first. The installer sets up the computer.

On the computer running Codex, send this to an AI agent with local terminal access, such as Codex, Claude Code or Antigravity.

> Read https://modex.page/install.md and install Modex Gateway on this computer. Start it at sign-in, verify the shared Codex desktop connection, then show the pairing QR code locally.

The agent downloads the matching gateway from GitHub Releases, checks SHA-256, sets up automatic startup at sign-in and verifies the shared desktop. No Go installation or manual PowerShell commands are needed.

If already shared, continue. For a private desktop, finish active work, then fully quit and reopen ChatGPT once (⌘Q on Mac, Ctrl+Q on Windows). Scan the code in Modex on your phone. It works once within five minutes. Paired devices can immediately control chats under the desktop policy. To allow permission changes or remove a device, open **已配对设备**.

[install.md](https://modex.page/install.md) · [Versioned installation guide](https://github.com/GHSaiMo/codex-mobile/releases/latest/download/install.md)

## Manual source installation on Mac

### 1. Install Modex Gateway on the Mac

Sign in to Codex on the desktop first. You need Git, Go 1.26.9 or later and Xcode. The [installer](host/install-macos.sh) checks for the CLI bundled with ChatGPT. Run it as the signed-in macOS user, without `sudo`.

```sh
git clone https://github.com/GHSaiMo/codex-mobile.git
cd codex-mobile
./host/install-macos.sh
export PATH="$HOME/.local/bin:$PATH"
modex
```

`modex` displays the pairing QR in your terminal and opens the local management page. The installer creates `~/.local/bin/modex` and leaves shell profiles alone. The `export` above lasts for this terminal session. In a new shell you can also run `~/.local/bin/modex` directly.

 The installer places the gateway, desktop adapter and panel launcher in `~/.codex-mobile/bin`. It registers `~/Library/LaunchAgents/local.codexmobile.gateway.plist` to start the gateway at login. You can close the page after pairing.

### 2. Connect the official desktop

New installations enable shared launch by default. Upgrades preserve an explicit opt-out. **Let running tasks finish and save your work before quitting.** If Codex was already open during installation, quit it completely with **⌘Q** once. Reopen the official app from the Dock, Spotlight or Applications.

In the gateway panel, look under **Codex 服务** for **共享桌面** and an App Server PID. **默认共享启动已就绪** only confirms how the next launch is configured. A running desktop with a private standard I/O connection cannot switch in place. After a restart the gateway rediscovers the server and Modex reconnects in the foreground. Reconnection never resubmits a message.

### 3. Install the mobile app

#### Android preview

Open `android/` in Android Studio or use the included Gradle wrapper with JDK 17, Android SDK Platform 36 and Build Tools 36.0.0. Select one USB device or emulator with `ANDROID_SERIAL` if more than one is attached.

```sh
cd android
./gradlew installPreview
```

In Windows PowerShell use `.\gradlew.bat installPreview`. The optimized preview has its own package name and uses the developer’s local debug signing key. To keep its pairing, update from the same signing environment. See the [Android guide](android/README.md) for APK paths, checks and platform differences.

#### iPhone

From the repository root, copy the local signing template once.

```sh
cp -n ios/Local.xcconfig.example ios/Local.xcconfig
open ios/CodexMobile.xcodeproj
```

Set `DEVELOPMENT_TEAM` and a unique `PRODUCT_BUNDLE_IDENTIFIER` in `ios/Local.xcconfig`. Select the **CodexMobile** scheme and your iPhone in Xcode, then press **⌘R**. The app appears as **Modex**. For a simulator build you can skip the signing override.

For remote updates on a registered iPhone, see [Private installation over Tailscale](docs/IOS_OTA.md#english). The optional installer serves one signed build for up to 30 minutes. You confirm the update in Safari.

### 4. Pair and start using immediately

1. On the Mac, run `modex` or click **生成配对码** (generate pairing code) on the panel. Useful CLI commands: `modex open` (open panel), `modex status` (check shared launch), `modex version` (print version), `modex update` / `modex upgrade` (check & update gateway with SHA-256 verification, supports `--check`), `modex restart` (restart gateway), and `modex logs` (tail diagnostic logs).
2. On the phone, tap **扫描电脑端配对二维码** (scan to pair). Allow network access when prompted. Scan with the camera or pick a QR image from your gallery. For manual pairing, tap **粘贴配对链接或手动输入** and choose your computer's platform. Run `~/.local/bin/modex link` in Terminal on macOS or `& "$HOME\.codex-mobile\bin\modex.exe" link` in Windows PowerShell. Paste the single-use link on your phone. Keep both the link and the QR code private.
3. **Pairing enables the standard mobile controls** (conversations, approvals, workspace search, models, tools/skills/plugins/memory/schedules, and quotas — matching Multigravity's zero-friction flow). Standard controls work with ChatGPT accounts, OpenAI API keys, and custom model providers. To change a conversation’s permissions, the desktop must identify the account and you must enable the option for that device. Click **移除设备** on the panel anytime to unpair a device.

> [!IMPORTANT]
> Messages and approvals from your phone inherit the desktop Codex session's tool and sandbox policies. Pair only trusted personal devices.

### Gateway Environment File (`~/.codex-mobile/.env`)

The gateway automatically loads `~/.codex-mobile/.env` on startup (or a custom path via `MODEX_ENV`; existing process environment variables take precedence), so macOS and Windows users do not need to edit LaunchAgent plists or system env vars—and settings persist across upgrades:

```env
# Custom self-hosted relay dispatcher URL
# MODEX_RELAY_DISPATCHER=https://relay.example.com

# Custom per-file relay limit in MiB (10..256, default 64; effective ONLY with a self-hosted non-official MODEX_RELAY_DISPATCHER;
# official *.modex.page relays always enforce 64 MiB. Also raise MGY_RELAY_MAX_REQ_BODY_MB >= value + 16 on your relay VPS,
# raise MODEX_MAX_UPLOAD_MB if exceeding 200 MiB, and use grey-cloud direct DNS above 100 MiB)
# MODEX_CUSTOM_RELAY_MAX_MB=200

# Direct LAN single-file upload limit in MiB (10..4096, default 200)
# MODEX_MAX_UPLOAD_MB=200

# Disable cloud relay (LAN direct only)
# MODEX_RELAY_DISABLE=1
```

Run `modex restart` after editing `.env`, and `modex logs` to inspect slow-probe and disconnect diagnostics.

### Away from home with Tailscale

Pair on the LAN first. Modex still uses the Mac’s saved LAN address when you travel. If a [Tailscale subnet router](https://tailscale.com/docs/features/subnet-routers) already covers that address and your policy permits TCP `47357`, upgrade the gateway alone. Keep the current pairing. The Mac can remain off the tailnet.

- **Default source NAT (SNAT)** · Open Modex as usual. The gateway sees the router’s LAN address.
- **Preserved source address** · Run `modex open` on the Mac. Under **已配对设备**, expand **Tailscale 子网路由** for the paired phone. Enter the **phone’s own Tailscale IPv4 address** and click **保存地址**. Pull to refresh in Modex, then reload the panel. Look for **Tailscale 子网** beside the latest sync time. Clear the address and save to remove the binding and keep LAN access.

The phone needs a route to the Mac’s LAN address. Both clients use the saved private IPv4 addresses. Direct `100.x` and MagicDNS endpoints are unsupported. Android has been tested on LAN. Remote Android access through a subnet router still needs device testing.

## Everyday controls

These instructions describe the current source tree. If you use a release, check both the mobile app and gateway versions. Options missing from an older gateway stay hidden or prompt for an update.

- **Multiple hosts** · Pair another computer in **设置 → 已配对主机**. Tap or swipe the Home title to switch. Each host has its own pins, project order and model favorites.
- **Organize chats** · Group by project or status. Swipe right to pin locally or left to archive an idle chat. Archiving and restoring sync with the desktop.
- **Filter by project** · With **项目聚合** enabled, tap the folder icon on a chat card to filter by project. Tap it again to clear the filter. Tap the project name to open the chat.
- **Share token usage** · In **账户与配额 → Token 历史**, preview a poster at the upper left or a report at the upper right. Images are generated on the phone.
- **Account and quotas** · Tap the quota strip to check the plan, remaining allowances and reset times. [Cockpit Tools](https://github.com/jlcodes99/cockpit-tools) supplies read-only local backup quotas and optional account switching. See the [user guide](docs/GUIDE.md#switch-hosts-and-check-allowances).
- **New chat** · Tap **+** on the home screen to choose a project. A project filter takes you directly to its draft. Hold **+** for an independent conversation. The host creates the conversation on first send.
- **Model and effort** · Choose two favorites in **设置 → 模型**. Tap the model chip to switch. Hold and slide up to a model, then right to a reasoning level. Release to select. Changing it mid-turn applies to the next new turn.
- **Conversation permissions** · Tap the shield beside the model in a draft or idle chat. After enabling **允许切换会话权限** under **已配对设备**, choose read-only or workspace access. Full access requires a second grant and confirmation. Sending applies the choice to this chat and subsequent turns on both devices. [See the risks and how to switch back](docs/GUIDE.md#conversation-permissions).
- **Long conversations** · Tap the turn counter below the title. In **设置 → 对话界面 → 工具执行详情** choose a one-line summary, expanded steps or hidden tool activity. Failures and approval prompts remain visible.
- **Steer or queue** · The curved arrow adds to the active turn. **加入队列** queues a separate message that may run automatically. The red square interrupts the displayed turn. A background command can continue after interruption.
- **Desktop photos** · Tap a supported image above your message to preview it. On iPhone, tap **Retry** if the preview fails. A deleted temporary image may no longer be available.

See the [user guide](docs/GUIDE.md) for photos, quotes, branches, file review, approvals and desktop boundaries.

## How it works

```mermaid
flowchart LR
  phone["Modex · iPhone / Android"]
  subgraph mac["Your Mac"]
    gateway["Modex Gateway"]
    desktop["Codex desktop"] <--> adapter["Desktop adapter"]
    adapter <--> server["Codex App Server"]
    gateway <--> server
  end
  phone <-->|TLS over LAN or Tailscale subnet| gateway
```

The official desktop and the gateway connect to the same App Server through a private Unix socket. The adapter translates the desktop’s standard I/O. The Mac runs the tools and keeps the signed-in session. The [protocol notes](docs/PROTOCOL.md) describe the checks on processes, accounts and turn IDs.

### Privacy and pairing

- A pairing QR code carries a one-time invitation and the gateway certificate fingerprint. It expires after five minutes or one successful use. Keep it, the local panel URL and `~/.codex-mobile` private.
- The phone pins the certificate and connects over TLS on TCP `47357`. iOS stores the device credential in Keychain. Android uses a private, backup-excluded file encrypted with an Android Keystore key. The gateway stores a hash of the device credential. The raw App Server endpoint stays on the Mac.
- Modex provides no public relay. Keep the port off the public internet. Codex and its tools can still contact their usual external services.
- Click **移除设备** anytime to unpair a device. Pair only trusted personal devices.

## Troubleshooting

| Symptom | What to check |
| --- | --- |
| The gateway is online but the desktop is missing | Check **共享桌面**. If macOS restored the desktop before the agent, choose **重新应用** if offered, then quit and reopen after work finishes. For a custom CLI or WebSocket configuration, try **单次启动共享桌面** and quit within 15 minutes. |
| The camera works but pairing fails | Generate a fresh code. Check Local Network permission, the Mac firewall and Wi-Fi client isolation. Both devices need the same private IPv4 subnet. |
| Modex works at home but fails over Tailscale | Check the [subnet route and phone address binding](#away-from-home-with-tailscale). If the Wi-Fi subnet overlaps your home network, try cellular with Tailscale connected. |
| Titles appear but chats will not open, or API-key login is blocked | Update Modex Gateway to the latest version: paired devices now have access to all chats by default, and API-key / custom-provider logins are supported. |
| A reply stopped updating | Bring Modex to the foreground. The list refreshes about every six seconds. The transcript uses a separate event stream and reloads recent turns after reconnecting. |
| A send or approval has no receipt | Check the latest desktop activity first. Retrying an uncertain write could repeat an action. |

### Updates and rollback

Pull the latest changes, rerun the installer and rebuild the mobile app. The installer restarts the gateway, briefly interrupting the phone connection. For Android, keep the same application ID and signing key. Keep the same iOS signing team and bundle ID when upgrading from **Codex Mobile**. The Xcode project, pairing scheme and data directory keep their original names. The installer replaces a recognized legacy launcher with **Modex Gateway.app**. Reopen the panel after a gateway restart.

Default shared launch sets `CODEX_CLI_PATH` in the current macOS graphical login. Other newly launched applications can see this variable. The adapter changes transport only for the official desktop’s default local server. The installer preserves a custom CLI or WebSocket setting and leaves the official app bundle, Dock and shell profiles untouched.

Check the preference with `~/.codex-mobile/bin/cmgateway shared-launch status`. To return to ordinary launches, choose **关闭默认共享** or run the first command below. Apps already running retain their environment. To also stop the gateway, finish active work and run the remaining commands.

```sh
~/.codex-mobile/bin/cmgateway shared-launch disable
launchctl disable "gui/$(id -u)/local.codexmobile.gateway"
launchctl bootout "gui/$(id -u)/local.codexmobile.gateway"
```

This keeps pairing data. To restore service, run `launchctl enable "gui/$(id -u)/local.codexmobile.gateway"`, rerun the installer and choose **开启默认共享**.

## Contributing and license

Start with [Contributing](CONTRIBUTING.md) and the [gateway protocol](docs/PROTOCOL.md). Please omit local addresses, pairing codes and private conversation content from [issues](https://github.com/GHSaiMo/codex-mobile/issues).

Modex uses the [MIT license](LICENSE). Its native UI and interaction patterns build on our sister project [Multigravity](https://github.com/GHSaiMo/antigravity-mobile). See the [original Multigravity license](ios/Multigravity-LICENSE.txt) and [third-party notices](THIRD_PARTY_NOTICES.md).
