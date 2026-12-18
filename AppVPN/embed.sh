#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
cd "$(dirname "$0")"
out="$1"
contents="$2"
signer="$3"
[[ "$signer" == "Developer ID Application:"* ]] || { echo "Use a Developer ID Application identity for App VPN." >&2; exit 1; }
: "${APPVPN_APP_PROFILE:?Specify the absolute host provisioning profile path}"
: "${APPVPN_EXTENSION_PROFILE:?Specify the absolute extension provisioning profile path}"
security cms -D -i "$APPVPN_APP_PROFILE" -o "$out/host.plist"
security cms -D -i "$APPVPN_EXTENSION_PROFILE" -o "$out/extension.plist"
python3 profiles.py "$out" "$contents"
id=$(plutil -extract CFBundleIdentifier raw "$contents/Info.plist").appvpn
ext="$contents/Library/SystemExtensions/$id.systemextension/Contents"
mkdir -p "$ext/MacOS"
cp "$out/Provider.plist" "$ext/Info.plist"
cp "$APPVPN_APP_PROFILE" "$contents/embedded.provisionprofile"
cp "$APPVPN_EXTENSION_PROFILE" "$ext/embedded.provisionprofile"
bash compile.sh "$out"
python3 notices.py > "$contents/Resources/AppVPN-licenses.txt"
cp "$out/AppVPN" "$ext/MacOS/"
codesign --force --timestamp --options runtime --sign "$signer" \
  --entitlements "$out/extension.entitlements" "${ext%/Contents}"
