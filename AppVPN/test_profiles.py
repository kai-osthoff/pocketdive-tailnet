# SPDX-License-Identifier: GPL-3.0-only
import datetime
import plistlib
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


class ProfileTests(unittest.TestCase):
    def test_entitlements(self):
        with tempfile.TemporaryDirectory() as output:
            root = Path(output)
            (root / "Info.plist").write_bytes(plistlib.dumps({}))
            for case in ("good", "wrong-team", "expired", "missing-capability"):
                for role in ("host", "extension"):
                    team = "TestTeam" if case != "wrong-team" or role == "host" else "OtherTeam"
                    app = "example.mac" + (".appvpn" if role == "extension" else "")
                    rights = {
                        "com.apple.developer.team-identifier": team,
                        "com.apple.application-identifier": team + "." + app,
                        "com.apple.developer.system-extension.install": True,
                        "com.apple.developer.networking.networkextension":
                            [] if case == "missing-capability" else ["app-proxy-provider-systemextension"],
                    }
                    profile = {"Entitlements": rights, "ExpirationDate":
                               datetime.datetime(2020 if case == "expired" else 2090, 1, 1)}
                    (root / (role + ".plist")).write_bytes(plistlib.dumps(profile))
                proc = subprocess.run([sys.executable, "profiles.py", output, output],
                                      cwd=Path(__file__).parent, capture_output=True)
                self.assertEqual(proc.returncode == 0, case == "good", case)
                if case == "good":
                    ext = plistlib.loads((root / "extension.entitlements").read_bytes())
                    self.assertNotIn("com.apple.developer.system-extension.install", ext)
                    self.assertTrue(ext["com.apple.security.app-sandbox"])
