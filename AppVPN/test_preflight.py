# SPDX-License-Identifier: GPL-3.0-only
"""Exercise the preflight with synthetic apps, never the tester's keys or apps."""
import os
import subprocess
import tempfile
import unittest
from pathlib import Path


class PreflightTests(unittest.TestCase):
    def test_signing_metadata(self):
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp)
            (d / "Engine").mkdir()
            (d / "Engine/go.mod").write_text("go 1.26.12\n")
            app = d / "Applications/ChatGPT.app"
            app.mkdir(parents=True)
            script = Path(__file__).with_name("check-mac.sh").read_text()
            # Keep system folders and actual keychains out of these tests.
            script = script.replace('"/Applications/', '"$HOME/Applications/')
            script = script.replace("test -x /Applications/Tailscale.app/Contents/MacOS/Tailscale", "true")
            mocks = """
uname(){ echo 'Darwin arm64'; }
xcrun(){ return 0; }
security(){ echo 'Developer ID Application:'; }
mdfind(){ return 0; }
go(){ echo go1.26.12; }
codesign(){
  if [[ "$1" == -dv ]]; then
    echo "Identifier=$BUNDLE"
    echo "TeamIdentifier=$TEAM"
  fi
  return "$RESULT"
}
"""
            (d / "check.sh").write_text(mocks + script)
            for bundle, team, verify, valid in (
                ("com.openai.codex", "2DC432GLL2", 0, True),
                ("com.openai.chat", "2DC432GLL2", 0, True),
                ("com.openai.chat", "OTHER", 0, False),
                ("com.example.app", "2DC432GLL2", 0, False),
                ("com.openai.codex", "2DC432GLL2", 1, False),
            ):
                proc = subprocess.run(["bash", "check.sh"], cwd=tmp, text=True, capture_output=True,
                                      env=dict(os.environ, HOME=tmp, BUNDLE=bundle, TEAM=team,
                                               RESULT=str(verify)))
                self.assertEqual(proc.returncode == 0, valid, proc.stdout + proc.stderr)
                if valid:
                    self.assertIn("OK  ChatGPT.app (" + bundle + ")", proc.stdout)
