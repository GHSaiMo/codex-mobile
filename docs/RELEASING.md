# Releasing Modex

The [release workflow](../.github/workflows/release.yml) publishes all five packages together. A pull request touching release tooling or a manual run on a branch only builds and tests. Only a stable tag on a commit in `main` can sign and publish.

## Cut a release

1. Choose the next stable `X.Y.Z` and increment the shared integer build number. Update `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in [iOS](../ios/Base.xcconfig), `versionName` and `versionCode` in [Android](../android/app/build.gradle.kts), and `CFBundleShortVersionString` and `CFBundleVersion` in the [Mac launcher](../host/macos/Info.plist). Run `python3 scripts/release/common.py`. Optionally add bilingual highlights in `docs/releases/vX.Y.Z.md`.
2. Merge the changes and check out the intended commit on `main`. Verify the release builds before tagging. Run the following from a clean checkout, substituting the new version.

```sh
git fetch origin main --tags
git merge-base --is-ancestor HEAD origin/main
git tag -a vX.Y.Z -m 'Modex vX.Y.Z'
git push origin refs/tags/vX.Y.Z
```

3. Watch **Actions → Release Modex**. It tests the Go host, builds both phones and three gateways, signs the Android package, checks all versions and the signer, and prepares a draft. It compares the GitHub digests and freshly downloaded bytes to the local files before publishing as Latest.
4. Confirm the seven assets below. Download the five packages and `checksums.txt` into an empty folder and run `shasum -a 256 -c checksums.txt`. Check the public installation guide and verify that pairing still opens on a clean client. Use a dedicated test host for installation checks.

| File | Purpose |
| --- | --- |
| `Modex-vX.Y.Z.apk` | Signed Android 10+ build with the stable application ID |
| `Modex-vX.Y.Z-unsigned.ipa` | Unsigned arm64 iPhone build for iOS 17+ |
| `modex-darwin-arm64.tar.gz` | Apple silicon gateway and `install.sh` |
| `modex-darwin-amd64.tar.gz` | Intel Mac gateway and `install.sh` |
| `modex-windows-amd64.zip` | Windows 10 (2004+) / Windows 11 x64 gateway and `install.ps1` |
| `checksums.txt` | SHA-256 of each of the five packages |
| `install.md` | AI setup guide pinned to this tag, source commit and manifest hash |

The [latest guide](https://github.com/GHSaiMo/codex-mobile/releases/latest/download/install.md) resolves to the versioned file in the latest release. Setup must use its pinned URLs for the remaining downloads. The Android app needs a separate pairing from local `.debug` or `.preview` variants. The IPA has no Apple signing identity or provisioning profile.

## Signing and recovery

- Keep `v*` tag creation, updates and deletion restricted to trusted maintainers. Restrict the GitHub Actions environment `android-release` to tags matching `v*`. It needs `MODEX_KEYSTORE_BASE64` (Base64 PKCS#12, alias `modex-release`) and `MODEX_KEYSTORE_PASSWORD`. Store a private backup outside the repository. Never print or commit either value.
- The signing job has no checkout and receives only an unsigned APK. The release job checks the public [certificate fingerprint](../android/release-cert.sha256). Preserve the signing key across upgrades. A mismatch is a release blocker.
- Use **Re-run failed jobs** for transient errors before a draft is created. If a draft already exists, inspect its tag, commit, assets and release state before taking action. The script refuses to replace a draft or public release. Never move a published tag. Make fixes on `main` and release a newer version.
- Local checks on macOS use a clean checkout without `ios/Local.xcconfig`. Run `python3 scripts/release/build.py` for the IPA and gateway archives. Build `assembleRelease` in `android/` with JDK 17 and Android SDK 36. Place the approved signed APK in `dist/release/` with the four other packages and run `python3 scripts/release/verify.py`. Keep private signing files outside that directory.
