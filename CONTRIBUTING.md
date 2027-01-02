# Contributing to Modex

Modex is the Codex companion to [Multigravity](https://github.com/GHSaiMo/antigravity-mobile). Keep the [English](README.md) and [Chinese](README_ZH.md) setup instructions in sync. Document new gestures or permission changes in both [user guides](docs/GUIDE.md) ([简体中文](docs/GUIDE_ZH.md)).

## Layout

- [host/cmd/cmgateway](host/cmd/cmgateway) provides pairing, the local management page, scoped App Server requests and live events.
- [host/cmd/desktop](host/cmd/desktop) bridges the desktop's standard I/O to a user-only Unix socket.
- [host/cmd/panel](host/cmd/panel) opens the local control page.
- [android](android/README.md) contains the native Kotlin and Compose app, ZXing scanner, pinned OkHttp transport and Android Keystore-backed host profiles.
- [ios/CodexMobile](ios/CodexMobile) contains the SwiftUI app, QR scanner, pinned network client and Keychain storage.

For a desktop upgrade, compare the [App Server method inventory](docs/APP_SERVER.md#check-an-upgrade-offline) against both schema exports. Then test the affected operations in isolation. Keep [the mobile protocol](docs/PROTOCOL.md) in sync with changes to the gateway.

## Shared artwork

The [iPhone app icon](ios/CodexMobile/Assets.xcassets/AppIcon.appiconset/AppIcon.png) is the source for the cloud M. Run `(cd ios && swift Icon.swift)` on macOS to update the iPhone welcome logo, the README image, the Android source bitmap and the copy embedded in the gateway panel. The Mac installer builds its Finder icon from the same app icon. Keep the existing project name, bundle identifiers and pairing scheme compatible with earlier installations.

## Local checks

For release packaging, signing and tagged builds, see the [release checklist](docs/RELEASING.md).

From the repo root on macOS, run

```sh
(cd host && go test -race ./... && go vet ./... && go build ./...)
bash -n host/install-macos.sh
git diff --check
```

For Android, use JDK 17 and Android SDK 36. On Windows, replace `./gradlew` with `.\gradlew.bat`.

```sh
(cd android && ./gradlew testDebugUnitTest lintDebug assembleDebug assemblePreview assembleRelease)
```

Check the optimized preview on an isolated emulator. Cover camera permission denial, photo import, process recreation, rotation, the compact landscape composer, large text, night mode and tablet layout. Check project selection, swipe gestures and visible controls against Multigravity. Use a fresh, scoped pairing for real desktop verification. Keep APKs, keystores, QR images and machine paths out of Git.

The native [pairing checks](ios/Tests/PairingChecks.swift) run offline on macOS. They exercise QR decoding, invitation parsing, legacy devices, address selection and uncertain writes without opening a network connection or using the Keychain.

```sh
(
  set -eu
  tmp=$(mktemp -d)
  trap 'rm -f "$tmp/check" && rmdir "$tmp"' EXIT
  xcrun swiftc -warnings-as-errors ios/CodexMobile/Pairing.swift \
    ios/CodexMobile/E2EE.swift ios/CodexMobile/RelayPoolResolver.swift \
    ios/CodexMobile/PinnedTrust.swift \
    ios/CodexMobile/GatewayRequest.swift ios/CodexMobile/QRImageDecoder.swift \
    ios/Tests/PairingChecks.swift -o "$tmp/check"
  "$tmp/check"
  xcrun swiftc -warnings-as-errors ios/CodexMobile/ComposerPrediction.swift \
    ios/Tests/ComposerPredictionChecks.swift -o "$tmp/check"
  "$tmp/check"
)
```

To build the simulator target without installing the gateway or signing into Codex, run

```sh
xcodebuild -project ios/CodexMobile.xcodeproj -scheme CodexMobile \
  -destination 'generic/platform=iOS Simulator' build
```

For a device, use [local signing overrides](ios/Local.xcconfig.example). The optional signed-in profile test is skipped by default. Setting `CM_TEST_SIGNED_IN_GUI=yes` launches a second desktop profile that uses the current account. It requires an installed gateway and a compatible desktop app.

### Compare one desktop composer suggestion on macOS

Use a disposable conversation with a completed turn. This optional check opens it in a temporary profile with the current account and conversation history. Opening the conversation may mark it as read. The test observes the desktop's own requests and local decision log. It does not request a prediction, type, send, or start a mobile listener. Keep the test binary and both inputs private.

```sh
(
  set -e
  cd host
  tmp=$(mktemp -d)
  trap 'rm -f "$tmp/probe" && rmdir "$tmp"' EXIT
  go test -c -o "$tmp/probe" ./cmd/desktop
  CM_TEST_PREDICTION_GUI=yes "$tmp/probe" -test.run '^TestPredictionProfile$' -test.v -test.timeout 7m
)
```

Enter one JSON line `{"Thread":"<thread UUID>","Turn":"<turn UUID>"}` on stdin. At `allowed`, read the full gray suggestion in that test window and enter it as a JSON string on the next line, excluding the shortcut hint. Leave the composer untouched. Use an empty string if it is absent or truncated. A match verifies just that observation. The desktop may skip a prediction, suppress it, or leave the composer empty. An inconclusive check never authorizes displaying a suggestion on a phone.

To check same-turn operation on a compatible desktop, use a disposable conversation and a paired test simulator. Grant access to that conversation only. Start a harmless wait from the desktop, steer it from the phone and compare the turn ID and final answer. In a separate turn check reconnect and interrupt. Also verify pagination, incremental text and withdrawal of access. Keep the evidence local. For optional grants, check that existing pairings start without the new grants, a late join replays pending prompts, a desktop resolution removes the mobile card and an outdated response fails. Use an isolated server with synthetic model responses for approval and file-change tests.

## Before sharing

Include a short description of the observed behavior and the checks you ran. For pairing changes, check invitation expiry, replay, revocation and a restart. Use a disposable conversation for any tests that could affect a task.

Keep machine-specific instructions, experiment transcripts and screenshots under the ignored `private-docs/` directory. Never attach live pairing codes, local control URLs, credentials or unredacted conversation data to a public issue.
