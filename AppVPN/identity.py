# SPDX-License-Identifier: GPL-3.0-only
"""Match the certificate references in both profiles to one local signing identity."""
import hashlib
import plistlib
import re
import subprocess
import sys
from pathlib import Path


def select(profiles, identities):
    candidates = {}
    for line in identities.splitlines():
        match = re.fullmatch(r'\s*\d+\) ([A-Fa-f0-9]{40}) "(Developer ID Application: .+)"\s*', line)
        if match:
            candidates[match[1].upper()] = match[2]
    allowed = set(candidates)
    for profile in profiles:
        # Match the fingerprint format printed by security find-identity.
        allowed.intersection_update(
            hashlib.sha1(cert).hexdigest().upper() for cert in profile["DeveloperCertificates"]
        )
    if not allowed:
        raise ValueError("Keine gemeinsame Developer-ID-Identität für beide Profile gefunden.")
    if len(allowed) != 1:
        raise ValueError("Mehrere passende Identitäten. Bitte die manuelle Signierung verwenden.")
    signer = candidates[allowed.pop()]
    if list(candidates.values()).count(signer) != 1:
        raise ValueError("Mehrere Schlüsselbund-Einträge mit identischem Namen. Zertifikate prüfen.")
    return signer


if __name__ == "__main__":
    try:
        folder = Path(sys.argv[1])
        profiles = [plistlib.loads((folder / (name + ".plist")).read_bytes())
                    for name in ("host", "extension")]
        identities = subprocess.check_output(
            ["/usr/bin/security", "find-identity", "-v", "-p", "codesigning"], text=True
        )
        print(select(profiles, identities))
    except ValueError as exc:
        sys.exit(str(exc))
    except (KeyError, OSError, TypeError, subprocess.CalledProcessError):
        sys.exit("Profile und lokale Developer-ID-Zertifikate prüfen.")
