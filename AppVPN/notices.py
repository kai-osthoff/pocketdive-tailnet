# SPDX-License-Identifier: GPL-3.0-only
"""Include the dependency licenses with signed optional builds."""
import json
import subprocess
from pathlib import Path

modules = json.loads(subprocess.check_output(["go", "mod", "edit", "-json"], cwd="Engine"))
for dep in modules["Require"]:
    name = dep["Path"]
    directory = subprocess.check_output(["go", "list", "-m", "-f", "{{.Dir}}", name],
                                        cwd="Engine", text=True).strip()
    if not directory or not (Path(directory) / "LICENSE").is_file():
        raise SystemExit("Missing license for " + name)
    print(name, dep["Version"])
    for notice in ("LICENSE", "NOTICE", "PATENTS"):
        path = Path(directory) / notice
        if path.is_file():
            print(path.read_text())
