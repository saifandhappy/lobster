"""Build the release checksums. Run from the project root before committing a runtime change."""

import hashlib
import sys
from pathlib import Path

FILES = (
    "install.sh", "update.sh", "uninstall.sh", "scripts/lifecycle.py",
    "lobster.sh", "lobster_runtime.py", "lobster_sources.py", "lobster-progress.lua",
    "install.ps1", "update.ps1", "uninstall.ps1", "windows-run.ps1",
)


def manifest(root):
    lines = []
    for name in FILES:
        data = (root / name).read_bytes().replace(b"\r\n", b"\n")
        if name.endswith(".ps1"):
            data = data.replace(b"\n", b"\r\n")
        lines.append(f"{hashlib.sha256(data).hexdigest()}  {name}\n")
    return "".join(lines).encode("ascii")


if __name__ == "__main__":
    root = Path(sys.argv[1]) if len(sys.argv) > 1 else Path.cwd()
    (root / "release.sha256").write_bytes(manifest(root))
