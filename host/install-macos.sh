#!/bin/bash
# Install under the current macOS login.
# No sudo or edits to ChatGPT.app. Set CODEX_CLI_PATH only in this GUI login.
set -euo pipefail
cd "$(dirname "$0")"
# The release packager flips only this flag. A checkout always builds from source.
prebuilt=false
[[ "$(uname -s)" == "Darwin" && "$(id -u)" != 0 ]] || { echo "Run as the macOS desktop user." >&2; exit 1; }
[[ -x /Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex ]] || {
  echo "Bundled Codex CLI missing. Check the installed ChatGPT.app version." >&2; exit 1;
}
base="$HOME/.codex-mobile"
cli="$HOME/.local/bin/modex"
if [[ -e "$cli" || -L "$cli" ]]; then
  [[ -L "$cli" && "$(readlink "$cli")" == "$base/bin/cmgateway" ]] || {
    echo "已有其他程序占用 $cli，未覆盖。" >&2; exit 1;
  }
fi
label=local.codexmobile.gateway
domain="gui/$(id -u)"
config="$HOME/Library/LaunchAgents/$label.plist"
app="$HOME/Applications/Modex Gateway.app"
legacy="$HOME/Applications/Codex Mobile Gateway.app"
if [[ -e "$app" || -L "$app" ]]; then
  [[ ! -L "$app" && "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" == local.codexmobile.start ]] || {
    echo "Unrecognized app at $app" >&2; exit 1;
  }
fi
umask 077
mkdir -p "$base/bin" "$base/run" "$HOME/Library/LaunchAgents" "$HOME/Applications"
for d in "$base" "$base/bin" "$base/run"; do
  [[ ! -L "$d" && -O "$d" && "$(stat -f %Lp "$d")" == 700 ]] || {
    echo "Expected a private directory owned by this user: $d" >&2; exit 1;
  }
done
mkdir -p "$HOME/.local/bin"
stage=$(mktemp -d "$base/install.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
bundle="$stage/Modex Gateway.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp macos/Info.plist "$bundle/Contents/"
# Package the same cloud M used by the iPhone app for Finder and Spotlight.
icon="../ios/CodexMobile/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
if $prebuilt; then icon="./AppIcon.png"; fi
icons="$stage/Modex.iconset"
mkdir "$icons"
for size in 16 32 128 256 512; do
  /usr/bin/sips -z "$size" "$size" "$icon" --out "$icons/icon_${size}x${size}.png" >/dev/null
  /usr/bin/sips -z "$((size*2))" "$((size*2))" "$icon" --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
/usr/bin/iconutil -c icns "$icons" -o "$bundle/Contents/Resources/Modex.icns"
cp "macos/$label.plist" "$stage/service.plist"
plutil -remove ProgramArguments "$stage/service.plist"
plutil -insert ProgramArguments -xml '<array/>' "$stage/service.plist"
plutil -insert ProgramArguments.0 -string "$base/bin/cmgateway" "$stage/service.plist"
plutil -replace EnvironmentVariables.HOME -string "$HOME" "$stage/service.plist"
plutil -lint "$stage/service.plist" "$bundle/Contents/Info.plist"
if $prebuilt; then
  cp -p ./cmgateway "$stage/cmgateway"
  cp -p ./cm-desktop "$stage/cm-desktop"
  cp -p ./CodexMobileGateway "$bundle/Contents/MacOS/CodexMobileGateway"
else
  go test ./...
  go build -trimpath -o "$stage/cmgateway" ./cmd/cmgateway
  go build -trimpath -o "$stage/cm-desktop" ./cmd/desktop
  go build -trimpath -o "$bundle/Contents/MacOS/CodexMobileGateway" ./cmd/panel
fi
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"
mv "$stage/cmgateway" "$base/bin/cmgateway"
mv "$stage/cm-desktop" "$base/bin/cm-desktop"
if [[ ! -L "$cli" ]]; then ln -s "$base/bin/cmgateway" "$cli"; fi
if [[ -e "$app" ]]; then mv "$app" "$stage/previous.app"; fi
if ! mv "$bundle" "$app"; then
  if [[ -e "$stage/previous.app" ]]; then mv "$stage/previous.app" "$app"; fi
  exit 1
fi
# Only retire a recognized earlier launcher after its replacement is in place.
if [[ -d "$legacy" && ! -L "$legacy" && -O "$legacy" &&
      -x "$legacy/Contents/MacOS/CodexMobileGateway" &&
      "$(plutil -extract CFBundleIdentifier raw "$legacy/Contents/Info.plist" 2>/dev/null)" == local.codexmobile.start ]]; then
  mv "$legacy" "$stage/previous-name.app"
fi
mv "$stage/service.plist" "$config"
# Newly installed or upgraded gateways default to shared launches. Keep opt-outs.
if [[ ! -e "$base/shared-launch" && ! -L "$base/shared-launch" ]]; then
  ( set -C; printf 'enabled\n' >"$base/shared-launch" )
fi
if launchctl print "$domain/$label" >/dev/null 2>&1; then
  # Keep existing GUI descendants independent on a gateway-only update.
  launchctl kickstart -k "$domain/$label"
else
  launchctl bootstrap "$domain" "$config"
fi
for i in {1..40}; do
  if [[ -s "$base/panel-url" ]] && /usr/sbin/lsof -nP -a -c cmgateway -iTCP:47357 -sTCP:LISTEN -t >/dev/null 2>&1; then
    echo "Gateway online. Open $app to pair or launch the shared desktop."
    if [[ "$(command -v modex || true)" == "$cli" ]]; then
      echo "运行 modex 开始配对。"
    else
      echo '运行 ~/.local/bin/modex 开始配对。如需短命令，请将 ~/.local/bin 放在 PATH 前面。'
    fi
    "$base/bin/cmgateway" shared-launch status || echo "Check the default launch setting in the local panel." >&2
    exit 0
  fi
  sleep 0.5
done
echo "Gateway unavailable. Inspect launchctl print $domain/$label and TCP port 47357." >&2
exit 1
