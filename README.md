# Codex Mobile

[简体中文](README_ZH.md) · [Contributing](CONTRIBUTING.md) · [MIT](LICENSE)

An experimental, unofficial iPhone companion for Codex on macOS. Pair with your Mac over a trusted local network to see projects, recent conversations and which conversations are running.

**Version 0.1 is read-only.** The iPhone app shows a title or short preview. Full transcripts, message sending, interruption, and approvals are outside this version.

## How it works

The Go gateway runs as a per-user LaunchAgent. Its local control panel starts the installed ChatGPT desktop app in shared mode. A small adapter translates desktop standard I/O to a private Unix socket. The desktop and the gateway can then use the same bundled Codex App Server.

The iPhone connects to the gateway over TLS on TCP port `47357`. The QR code contains a single-use invitation and a certificate fingerprint. The app keeps its device credential in Keychain. The desktop's raw RPC interface stays on the Mac.

## Run it

You need macOS, the ChatGPT app with its bundled Codex CLI in `/Applications/ChatGPT.app`, a signed-in Codex account, Go 1.26.9 and Xcode. The iPhone target requires iOS 17 or later.

### 1. Install the gateway

From the repository root, as the logged-in desktop user, run

```sh
./host/install-macos.sh
open "$HOME/Applications/Codex Mobile Gateway.app"
```

The [installer](host/install-macos.sh) builds the gateway, desktop adapter and panel launcher. It places the binaries in `~/.codex-mobile/bin` and registers `~/Library/LaunchAgents/local.codexmobile.gateway.plist` for login and automatic restart. Running it again restarts the gateway.

### 2. Start a shared desktop

Wait for any running tasks to finish and save your work. In the local panel, choose **启动新版共享桌面**. If ChatGPT is already running, quit with ⌘Q. The gateway waits up to 15 minutes for it to close and launches it again. Refresh the panel to verify **共享桌面**.

A desktop already using a private standard I/O channel cannot switch live. Closing the desktop can interrupt in-flight work. To return to the default launch mode, quit after your tasks finish and open ChatGPT directly.

### 3. Build and pair the iPhone app

For a physical phone, copy the signing template once, then set your development team and unique bundle identifier in `ios/Local.xcconfig`. The simulator can use the project defaults.

```sh
cp -n ios/Local.xcconfig.example ios/Local.xcconfig
open ios/CodexMobile.xcodeproj
```

Run the `CodexMobile` scheme. Put both devices on the same private IPv4 subnet. In the Mac panel choose **生成配对码** and on the iPhone choose **扫码配对**. Allow local network access. Use the camera or select the image from Photos. The invitation expires after five minutes or the first successful pairing.

## Privacy and limitations

- A paired device can read project names, conversation titles or the first line of a preview, and activity status. Keep the QR code, panel URL and `~/.codex-mobile` private. Revoke a device with **撤销访问** in the panel.
- The app refreshes approximately every 12 seconds in the foreground. A conversation without a project ID may appear only under **全部对话**.
- The gateway targets local networks. There is no internet relay. Address or certificate changes may require re-pairing.
- Desktop launch behavior depends on the installed ChatGPT build. The panel distinguishes a shared desktop endpoint from a standalone daemon. The latter alone cannot establish which process owns an active conversation.

To disable automatic startup and stop the gateway, finish your work first, then run

```sh
launchctl disable "gui/$(id -u)/local.codexmobile.gateway"
launchctl bootout "gui/$(id -u)/local.codexmobile.gateway"
```

This preserves local pairing data. To enable it again, run `launchctl enable "gui/$(id -u)/local.codexmobile.gateway"` and rerun the installer.

## License

[MIT](LICENSE). The scanner adapts code from [Multigravity](ios/Multigravity-LICENSE.txt). See [third-party notices](THIRD_PARTY_NOTICES.md) for dependency licenses.
