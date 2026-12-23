#!/bin/bash
# Build the three Go binaries, then install under the current macOS login.
# No sudo or edits to ChatGPT.app. Set CODEX_CLI_PATH only in this GUI login.
set -euo pipefail
cd "$(dirname "$0")"
[[ "$(uname -s)" == "Darwin" && "$(id -u)" != 0 ]] || { echo "Run as the macOS desktop user." >&2; exit 1; }
[[ -x /Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex ]] || {
  echo "Bundled Codex CLI missing. Check the installed ChatGPT.app version." >&2; exit 1;
}
base="$HOME/.codex-mobile"
label=local.codexmobile.gateway
domain="gui/$(id -u)"
config="$HOME/Library/LaunchAgents/$label.plist"
app="$HOME/Applications/Codex Mobile Gateway.app"
if [[ -e "$app" ]]; then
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
stage=$(mktemp -d "$base/install.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
bundle="$stage/Codex Mobile Gateway.app"
mkdir -p "$bundle/Contents/MacOS"
cp macos/Info.plist "$bundle/Contents/"
cp "macos/$label.plist" "$stage/service.plist"
plutil -replace ProgramArguments.0 -string "$base/bin/cmgateway" "$stage/service.plist"
plutil -replace EnvironmentVariables.HOME -string "$HOME" "$stage/service.plist"
plutil -lint "$stage/service.plist" "$bundle/Contents/Info.plist"
go test ./...
go build -trimpath -o "$stage/cmgateway" ./cmd/cmgateway
go build -trimpath -o "$stage/cm-desktop" ./cmd/desktop
go build -trimpath -o "$bundle/Contents/MacOS/CodexMobileGateway" ./cmd/panel
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"
mv "$stage/cmgateway" "$base/bin/cmgateway"
mv "$stage/cm-desktop" "$base/bin/cm-desktop"
if [[ -e "$app" ]]; then mv "$app" "$stage/previous.app"; fi
if ! mv "$bundle" "$app"; then
  if [[ -e "$stage/previous.app" ]]; then mv "$stage/previous.app" "$app"; fi
  exit 1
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
    "$base/bin/cmgateway" shared-launch status || echo "Check the default launch setting in the local panel." >&2
    exit 0
  fi
  sleep 0.5
done
echo "Gateway unavailable. Inspect launchctl print $domain/$label and TCP port 47357." >&2
exit 1
