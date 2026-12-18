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
required=$(awk '$1 == "go" {print $2; exit}' Engine/go.mod)
if ! command -v go >/dev/null; then
  echo "CHECK  Go missing from PATH. Install Go $required or newer from https://go.dev/dl/"
  failed=1
elif version=$(GOTOOLCHAIN=local go env GOVERSION 2>/dev/null) && [[ "$version" == go[0-9]* ]]; then
  if (cd Engine && GOTOOLCHAIN=local go list -m >/dev/null 2>&1); then
    echo "OK  $version"
  else
    echo "CHECK  Installed $version. Project requires Go $required or newer. Check GOTOOLCHAIN and go.mod."
    failed=1
  fi
else
  echo "CHECK  The go command did not report a Go version. Check PATH."
  failed=1
fi
check "Developer ID Application" bash -c 'security find-identity -v -p codesigning | grep -q "Developer ID Application:"'
check "Tailscale CLI" test -x /Applications/Tailscale.app/Contents/MacOS/Tailscale
for name in ChatGPT Codex; do
  case "$name" in
    ChatGPT) id=com.openai.chat ;;
    Codex) id=com.openai.codex ;;
  esac
  app=""
  for candidate in "/Applications/$name.app" "$HOME/Applications/$name.app"; do
    if [[ -d "$candidate" ]]; then app="$candidate"; break; fi
  done
  if [[ -z "$app" ]]; then
    app=$(mdfind "kMDItemCFBundleIdentifier == '$id'" 2>/dev/null | head -1 || true)
  fi
  if [[ -z "$app" || ! -d "$app" ]]; then
    echo "CHECK  $name not found in Applications or Spotlight."
    failed=1
    continue
  fi
  metadata=$(codesign -dv --verbose=4 "$app" 2>&1 || true)
  actual=$(printf '%s\n' "$metadata" | sed -n 's/^Identifier=//p')
  team=$(printf '%s\n' "$metadata" | sed -n 's/^TeamIdentifier=//p')
  if ! codesign --verify "$app" >/dev/null 2>&1; then
    echo "CHECK  $name signature could not be verified. Do not bypass code signing."
    failed=1
  elif [[ "$actual" != "$id" || "$team" != "2DC432GLL2" ]]; then
    echo "CHECK  $name unexpected signing metadata. Bundle=${actual:-unknown} Team=${team:-unknown}"
    failed=1
  else
    check "$name Apple signature and identifier" codesign --verify --test-requirement "=anchor apple generic and certificate leaf[subject.OU] = \"2DC432GLL2\" and identifier \"$id\"" "$app"
  fi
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
