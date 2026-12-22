"""Check the effective SwiftPM deployment target and both Launch Services declarations."""
import json
import plistlib
import subprocess
from pathlib import Path

root = Path(__file__).resolve().parent.parent
package = json.loads(subprocess.check_output(["swift", "package", "dump-package"], cwd=root))
versions = {p["platformName"]: p["version"] for p in package["platforms"]}
minimum = versions.get("macos")
if minimum != "27.0":
    raise SystemExit(f"Expected a macOS 27.0 deployment target, got {minimum!r}")
for path in ["Packaging/Info.plist", "Browser/Safari/Info.plist"]:
    declared = plistlib.loads((root / path).read_bytes()).get("LSMinimumSystemVersion")
    if declared != minimum:
        raise SystemExit(f"{path} requires {declared!r}, expected {minimum}")
print(minimum)
