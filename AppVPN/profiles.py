# SPDX-License-Identifier: GPL-3.0-only
"""Copy only required capabilities from the user's local Developer ID profiles."""
import datetime
import plistlib
import re
import sys
from pathlib import Path

out, contents = map(Path, sys.argv[1:])
network = "com.apple.developer.networking.networkextension"
install = "com.apple.developer.system-extension.install"
provider = "app-proxy-provider-systemextension"
team_key = "com.apple.developer.team-identifier"
app_key = "com.apple.application-identifier"


def read(path):
    return plistlib.loads(path.read_bytes())


def save(path, values):
    path.write_bytes(plistlib.dumps(values))


def validate(role):
    profile = read(out / (role + ".plist"))
    if profile["ExpirationDate"].replace(tzinfo=datetime.timezone.utc) <= datetime.datetime.now(datetime.timezone.utc):
        raise SystemExit("Expired provisioning profile")
    rights = profile["Entitlements"]
    team = rights[team_key]
    identifier = rights[app_key]
    if not (identifier.startswith(team + ".") and re.fullmatch(r"[a-zA-Z0-9.-]+", identifier)
            and provider in rights[network]):
        raise SystemExit("Use explicit Developer ID profiles with the app proxy capability")
    result = {team_key: team, app_key: identifier, network: [provider]}
    if role == "host":
        if rights.get(install) is not True:
            raise SystemExit("The host needs System Extension Install")
        result[install] = True
    else:
        result.update({"com.apple.security.app-sandbox": True,
                       "com.apple.security.network.client": True,
                       "com.apple.security.network.server": True})
    save(out / (role + ".entitlements"), result)
    return team, identifier[len(team) + 1:]


team, host = validate("host")
if validate("extension") != (team, host + ".appvpn"):
    raise SystemExit("Use the same team and the .appvpn suffix for the extension")
app = read(contents / "Info.plist")
app["CFBundleIdentifier"] = host
app["NSSystemExtensionUsageDescription"] = "Route ChatGPT and Codex through your selected WireGuard tunnel."
save(contents / "Info.plist", app)
ext = read(Path("Provider/Info.plist"))
ext["CFBundleIdentifier"] = host + ".appvpn"
ext["NetworkExtension"]["NEMachServiceName"] = team + "." + host + ".appvpn"
save(out / "Provider.plist", ext)
