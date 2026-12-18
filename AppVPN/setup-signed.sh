#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Run only on the owner's Mac. No installation or VPN activation.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$(uname -sm)" == "Darwin arm64" ]] || { echo "Apple silicon Mac required"; exit 1; }
case "${1:-}" in
  --check-only|"") ;;
  *) echo "Usage: bash AppVPN/setup-signed.sh [--check-only]"; exit 1 ;;
esac
export GOTOOLCHAIN=auto
(cd AppVPN/Engine && go version)
unset APPVPN_APP_PROFILE APPVPN_EXTENSION_PROFILE
bash AppVPN/check-mac.sh
previous_umask=$(umask)
umask 077
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
choose_profile() {
  local file
  file=$(/usr/bin/osascript - "$1" <<'APPLESCRIPT'
on run argv
  set selectedProfile to choose file with prompt (item 1 of argv)
  return POSIX path of selectedProfile
end run
APPLESCRIPT
  )
  case "$file" in
    *.provisionprofile|*.mobileprovision) ;;
    *) echo "Bitte ein Apple-Provisioning-Profil auswählen."; exit 1 ;;
  esac
  cp "$file" "$temp/$2.provisionprofile"
  /usr/bin/security cms -D -i "$temp/$2.provisionprofile" -o "$temp/$2.plist"
}
choose_profile "1/2 · Developer-ID-Profil der Pocketdive-Menü-App" host
choose_profile "2/2 · Developer-ID-Profil der Erweiterung mit Endung .appvpn" extension
cp Mac/Info.plist "$temp/Info.plist"
(cd AppVPN && python3 profiles.py "$temp" "$temp")
POCKETDIVE_SIGNER=$(python3 AppVPN/identity.py "$temp")
export POCKETDIVE_SIGNER
export APPVPN_APP_PROFILE="$temp/host.provisionprofile"
export APPVPN_EXTENSION_PROFILE="$temp/extension.provisionprofile"
echo "OK  Beide Profile und die lokale Developer-ID-Identität passen zusammen."
if [[ "${1:-}" == --check-only ]]; then exit 0; fi
umask "$previous_umask"
POCKETDIVE_APP_VPN=1 bash setup-mac.sh
