"""Prints the notes of a GitHub release: the version's section of CHANGELOG.md, then how to
install the package.

    python tools/release_notes.py 0.4.0 [commit]
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

INSTALL = (
    "Copy `shelfmark.xtapp` to the root of the reader's SD card, then open it from "
    "**All files** on the reader to install it."
)


def changes(version):
    with open(os.path.join(ROOT, "CHANGELOG.md"), encoding="utf-8") as f:
        text = f.read()
    m = re.search(rf"^## {re.escape(version)}[^\n]*\n(.*?)(?=^## |\Z)", text, re.M | re.S)
    if not m or not m.group(1).strip():
        raise SystemExit(f"CHANGELOG.md has no section for version {version}")
    return m.group(1).strip()


def notes(version, commit=""):
    out = f"## Changes\n\n{changes(version)}\n\n## Installation\n\n{INSTALL}\n"
    if commit:
        out += f"\nBuilt from {commit}.\n"
    return out


if __name__ == "__main__":
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    sys.stdout.write(notes(sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else ""))
