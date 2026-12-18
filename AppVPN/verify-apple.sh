#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# No account, VPN credentials, device pairing or provisioning profiles required.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$(uname -sm)" == "Darwin arm64" ]] || { echo "Use an Apple silicon Mac with Xcode."; exit 1; }
for sdk in macosx iphoneos; do xcrun --sdk "$sdk" --show-sdk-path >/dev/null; done
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
echo "1/4  Source and synthetic profile checks"
for script in AppVPN/*.sh; do bash -n "$script"; done
sed -n '/^on run argv$/,/^end run$/p' AppVPN/setup-signed.sh | osacompile -o "$out/chooser.scpt" -
python3 -m unittest discover -s scripts
python3 -m unittest discover -s AppVPN
for file in Info.plist Mac/Info.plist AppVPN/Provider/Info.plist; do plutil -lint "$file"; done
echo "2/4  Mac menu and native host"
(cd Host && go mod download && go mod verify && go test -race ./... && go vet ./...)
bash Mac/build-host.sh "$out/pocketdive-host"
xcrun swiftc -target arm64-apple-macos14 Mac/*.swift -o "$out/Pocketdive"
bash Mac/verify-target.sh "$out/Pocketdive" "$out/pocketdive-host"
echo "3/4  Optional VPN build and synthetic WireGuard tests"
bash AppVPN/compile.sh "$out/vpn"
(cd AppVPN && python3 notices.py > "$out/notices.txt")
xcrun swiftc -D APP_VPN -target arm64-apple-macos14 Mac/*.swift -o "$out/PocketdiveVPN"
bash Mac/verify-target.sh "$out/PocketdiveVPN" "$out/vpn/AppVPN"
echo "4/4  Generic iPhone build"
xcodebuild -quiet -project Pocketdive.xcodeproj -scheme Pocketdive -configuration Debug \
  -destination 'generic/platform=iOS' -derivedDataPath "$out/iphone" CODE_SIGNING_ALLOWED=NO build
app="$out/iphone/Build/Products/Debug-iphoneos/Pocketdive.app"
test -f "$app/sky.webp"
cmp LICENSE "$app/LICENSE"
echo "PASS: unsigned Apple build checks. Device tests and Developer ID signing remain separate."
