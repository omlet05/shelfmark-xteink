"""Builds dist/shelfmark.xtapp, icon included.

    python build.py

xtpack.py can pack app/icon.png, but needs Pillow for it. Here the icon is drawn by icon.py
and handed straight to xtpack's 1-bit converter, so `cryptography` is the only dependency.
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import icon  # noqa: E402
import xtpack  # noqa: E402


def collect_icons(_app_dir):
    print(f"  icon: {icon.SIZE}x{icon.SIZE}, 1 bpp (icon.py)")
    return xtpack.build_xtab([("app_icon_s", xtpack.build_xic_1bpp(icon.Image()))])


xtpack.collect_icons = collect_icons

def check_version():
    """The version lives in the manifest and in the code: the two must match."""
    import json
    import re

    with open(os.path.join(HERE, "app", "manifest.json"), encoding="utf-8") as f:
        manifest = json.load(f)["version"]
    with open(os.path.join(HERE, "app", "index.lua"), encoding="utf-8") as f:
        code = re.search(r"^local VERSION = '([^']+)'", f.read(), re.M)
    if not code or code.group(1) != manifest:
        raise SystemExit(f"manifest version ({manifest}) differs from VERSION in index.lua "
                         f"({code.group(1) if code else 'missing'})")


if __name__ == "__main__":
    check_version()
    icon.write_preview(os.path.join(HERE, "icon-preview.png"))
    xtpack.pack(os.path.join(HERE, "app"), os.path.join(HERE, "dist", "shelfmark.xtapp"))
