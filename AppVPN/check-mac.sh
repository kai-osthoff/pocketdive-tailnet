#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Read-only preflight. Never dump a profile, identity or VPN configuration.
set -eu
cd "$(dirname "$0")"
[[ "$(uname -sm)" == "Darwin arm64" ]] || { echo "Apple silicon Mac required"; exit 1; }
failed=0
check() {
  local name="$1"
  shift
  if "$@" >/dev/null 2>&1; then echo "OK  $name"; else echo "CHECK  $name"; failed=1; fi
}
check "macOS SDK" xcrun --sdk macosx --show-sdk-path
check "iPhone SDK" xcrun --sdk iphoneos --show-sdk-path
check "Swift" xcrun swiftc --version
check "Go toolchain" bash -c 'cd Engine && GOTOOLCHAIN=local go list -m'
check "Developer ID Application" bash -c 'security find-identity -v -p codesigning | grep -q "Developer ID Application:"'
check "Tailscale CLI" test -x /Applications/Tailscale.app/Contents/MacOS/Tailscale
for name in ChatGPT Codex; do
  case "$name" in
    ChatGPT) id=com.openai.chat ;;
    Codex) id=com.openai.codex ;;
  esac
  check "$name signature and identifier" codesign --verify -R="anchor apple generic and certificate leaf[subject.OU] = \"2DC432GLL2\" and identifier \"$id\"" "/Applications/$name.app"
done
if [[ -n "${APPVPN_APP_PROFILE:-}" || -n "${APPVPN_EXTENSION_PROFILE:-}" ]]; then
  temp=$(mktemp -d)
  trap 'rm -rf "$temp"' EXIT
  cp ../Mac/Info.plist "$temp/Info.plist"
  check "Host profile" security cms -D -i "${APPVPN_APP_PROFILE:-}" -o "$temp/host.plist"
  check "Extension profile" security cms -D -i "${APPVPN_EXTENSION_PROFILE:-}" -o "$temp/extension.plist"
  check "Matching app IDs, team, expiry and entitlements" python3 profiles.py "$temp" "$temp"
else
  echo "Profiles not checked. Set APPVPN_APP_PROFILE and APPVPN_EXTENSION_PROFILE before signing."
fi
exit "$failed"
