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
  if (cd Engine && GOPROXY=off go list -m >/dev/null 2>&1); then
    echo "OK  $(cd Engine && GOPROXY=off go env GOVERSION) for this project (installed $version)"
  else
    echo "CHECK  Installed $version. Go $required or newer is required."
    echo "To download the project toolchain, run (cd AppVPN/Engine && GOTOOLCHAIN=auto go version)"
    failed=1
  fi
else
  echo "CHECK  The go command did not report a Go version. Check PATH."
  failed=1
fi
developer_identity() {
  security find-identity -v -p codesigning | grep -q 'Developer ID Application:'
}
check "Developer ID Application" developer_identity
check "Tailscale CLI" test -x /Applications/Tailscale.app/Contents/MacOS/Tailscale
# ChatGPT.app may itself carry the Codex bundle identifier. Do not
# require two installations or trust the filename to select a process.
found=0
seen=()
inspect_app() {
  local app="$1" previous name metadata actual team
  [[ -d "$app" ]] || return 0
  for previous in "${seen[@]:-}"; do
    [[ "$previous" != "$app" ]] || return 0
  done
  seen+=("$app")
  name=$(basename "$app")
  metadata=$(codesign -dv --verbose=4 "$app" 2>&1 || true)
  actual=$(printf '%s\n' "$metadata" | sed -n 's/^Identifier=//p')
  team=$(printf '%s\n' "$metadata" | sed -n 's/^TeamIdentifier=//p')
  if ! codesign --verify "$app" >/dev/null 2>&1; then
    echo "CHECK  $name signature could not be verified. Do not bypass code signing."
    failed=1
  elif [[ "$team" != "2DC432GLL2" || ( "$actual" != "com.openai.chat" && "$actual" != "com.openai.codex" ) ]]; then
    echo "CHECK  $name unexpected signing metadata. Bundle=${actual:-unknown} Team=${team:-unknown}"
    failed=1
  elif codesign --verify --test-requirement "=anchor apple generic and certificate leaf[subject.OU] = \"2DC432GLL2\" and identifier \"$actual\"" "$app" >/dev/null 2>&1; then
    echo "OK  $name ($actual) Apple signature and identifier"
    found=$((found + 1))
  else
    echo "CHECK  $name signature requirement failed."
    failed=1
  fi
}
for name in ChatGPT Codex; do
  inspect_app "/Applications/$name.app"
  inspect_app "$HOME/Applications/$name.app"
done
if [[ "$found" == 0 ]]; then
  for id in com.openai.chat com.openai.codex; do
    inspect_app "$(mdfind "kMDItemCFBundleIdentifier == '$id'" 2>/dev/null | head -1 || true)"
  done
fi
if [[ "$found" == 0 ]]; then
  echo "CHECK  No verified ChatGPT or Codex app found."
  failed=1
fi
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
