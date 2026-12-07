"""Construit dist/shelfmark.xtapp avec son icône.

    python3 build.py

xtpack.py sait intégrer app/icon.png, mais il lui faut Pillow. Ici l'icône est dessinée
par icon.py et passée directement au convertisseur 1 bit de xtpack.
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import icon  # noqa: E402
import xtpack  # noqa: E402


def collect_icons(_app_dir):
    print(f"  icône : {icon.SIZE}x{icon.SIZE}, 1 bpp (icon.py)")
    return xtpack.build_xtab([("app_icon_s", xtpack.build_xic_1bpp(icon.Image()))])


xtpack.collect_icons = collect_icons

def check_version():
    """La version figure dans le manifest et dans le code : elles doivent concorder."""
    import json
    import re

    with open(os.path.join(HERE, "app", "manifest.json"), encoding="utf-8") as f:
        manifest = json.load(f)["version"]
    with open(os.path.join(HERE, "app", "index.lua"), encoding="utf-8") as f:
        code = re.search(r"^local VERSION = '([^']+)'", f.read(), re.M)
    if not code or code.group(1) != manifest:
        raise SystemExit(f"version du manifest ({manifest}) différente de VERSION dans index.lua "
                         f"({code.group(1) if code else 'absente'})")


if __name__ == "__main__":
    check_version()
    icon.write_preview(os.path.join(HERE, "icon-preview.png"))
    xtpack.pack(os.path.join(HERE, "app"), os.path.join(HERE, "dist", "shelfmark.xtapp"))
