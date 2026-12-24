#!/bin/bash
# Start a short-lived, userspace Tailscale node for a single iOS test build.
# Usage: ./serve-ios.sh /path/to/signed.app-or.ipa PHONE_TAILSCALE_IP
set -euo pipefail
umask 077
die() { echo "$*" >&2; exit 1; }
[[ $# == 2 && $(uname -s) == Darwin && $(id -u) != 0 ]] ||
  die "Run on macOS as your desktop user with a signed .app or .ipa and the iPhone Tailscale address."
for tool in tailscale tailscaled go jq; do
  command -v "$tool" >/dev/null || die "Missing $tool"
done
root="$(cd "$(dirname "$0")" && pwd)"
pkg="$1"
ip="$2"
work="$(mktemp -d /tmp/modex-ota.XXXXXXXX)"
ts() { tailscale --socket="$work/tailscaled.sock" "$@"; }
cleanup() {
  trap - EXIT INT TERM HUP
  if [[ -n ${server:-} ]]; then
    kill "$server" 2>/dev/null || true
    wait "$server" 2>/dev/null || true
  fi
  if [[ -n ${daemon:-} ]]; then
    kill "$daemon" 2>/dev/null || true
    wait "$daemon" 2>/dev/null || true
  fi
  rm -rf -- "$work"
}
trap cleanup EXIT
trap 'exit 130' HUP INT TERM
case "$pkg" in
  *.app)
    codesign --verify --deep --strict "$pkg"
    [[ -f "$pkg/embedded.mobileprovision" ]] || die "No embedded provisioning profile."
    mkdir "$work/Payload"
    ditto "$pkg" "$work/Payload/$(basename "$pkg")"
    (cd "$work" && ditto -c -k --norsrc --keepParent Payload app.ipa)
    pkg="$work/app.ipa" ;;
  *.ipa) [[ -f "$pkg" ]] || die "Missing IPA." ;;
  *) die "Expected a signed .app or .ipa." ;;
esac
(cd "$root" && go build -o "$work/cmota" ./cmd/cmota)
echo "Issuing HTTPS certificates publicly records the temporary hostname and tailnet DNS suffix."
mkdir "$work/state"
tailscaled --socket="$work/tailscaled.sock" --state=mem: --statedir="$work/state" \
  --tun=userspace-networking --no-logs-no-support >"$work/daemon.log" 2>&1 &
daemon=$!
for ((i=0;i<100;i++)); do
  [[ -S "$work/tailscaled.sock" ]] && break
  sleep 0.1
done
[[ -S "$work/tailscaled.sock" ]] || die "Could not start the temporary Tailscale node."
ts up --hostname=modex-install --accept-routes=false --accept-dns=false --timeout=10m
ts status --json >"$work/status"
name="$(jq -er '.Self.DNSName | rtrimstr(".")' "$work/status")"
jq -e --arg name "$name" '.CertDomains | index($name) != null' "$work/status" >/dev/null ||
  die "Enable HTTPS certificates in the Tailscale DNS settings."
phone="$(jq -er --arg ip "$ip" '
  [.Peer[] | select(.OS == "iOS" and (.TailscaleIPs | index($ip))) | .TailscaleIPs | join(",")]
  | if length==1 then .[0] else error("Expected one iPhone in the tailnet") end' "$work/status")"
"$work/cmota" -ipa "$pkg" -phone "$phone" -host "$name" >"$work/urls" &
server=$!
for ((i=0;i<100;i++)); do
  [[ -s "$work/urls" ]] && grep -q '^http://127\.0\.0\.1:[0-9][0-9]*$' "$work/urls" && break
  kill -0 "$server" 2>/dev/null || die "Could not load the package."
  sleep 0.1
done
backend="$(sed -n 2p "$work/urls")"
[[ "$backend" =~ ^http://127\.0\.0\.1:[0-9]+$ ]] || die "Missing private backend."
ts cert --cert-file=- "$name" >/dev/null
ts serve --bg --https=443 "$backend" >/dev/null
ts serve status --json | jq -e '.TCP["443"].HTTPS and ([.AllowFunnel[]?] | any | not)' >/dev/null ||
  die "Expected private HTTPS only."
echo "Open in Safari on the selected iPhone. Keep this terminal open for up to 30 minutes. Stop with Ctrl-C."
head -1 "$work/urls"
wait "$server"
server=
