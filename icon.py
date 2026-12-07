"""L'icône de l'app : un livre avec son marque-page, 96x96, noir sur blanc.

Dessinée en Python pur (pas de Pillow sur cette machine). build.py l'intègre au paquet ;
lancé seul, ce fichier écrit un aperçu agrandi dans icon-preview.png.
"""
import os
import struct
import zlib

SIZE = 96


def draw():
    """Grille SIZE x SIZE : True = encre."""
    px = [[False] * SIZE for _ in range(SIZE)]

    def rect(x0, y0, x1, y1):
        for y in range(y0, y1):
            for x in range(x0, x1):
                px[y][x] = True

    # couverture : cadre épais, coins légèrement rabattus
    L, T, R, B, S = 14, 8, 82, 88, 5
    rect(L, T, R, T + S)
    rect(L, B - S, R, B)
    rect(L, T, L + S, B)
    rect(R - S, T, R, B)
    for dx, dy in ((0, 0), (1, 0), (0, 1)):
        for cx, cy in ((L, T), (R - 1, T), (L, B - 1), (R - 1, B - 1)):
            x = cx + (dx if cx == L else -dx)
            y = cy + (dy if cy == T else -dy)
            px[y][x] = False

    # dos du livre et tranche des pages
    rect(L + 11, T, L + 14, B)
    rect(L + 14, B - 15, R, B - 12)

    # marque-page : ruban plein, terminé en V
    x0, x1, top, bottom, notch = 50, 68, T, 56, 9
    mid = (x0 + x1) / 2 - 0.5
    for y in range(top, bottom):
        for x in range(x0, x1):
            depth = y - (bottom - notch)
            if depth < 0 or abs(x - mid) >= depth + 0.5:
                px[y][x] = True
    return px


class Image:
    """Le strict nécessaire de l'interface Pillow dont xtpack.build_xic_1bpp se sert."""

    size = (SIZE, SIZE)

    def __init__(self):
        self._px = draw()

    def convert(self, _mode):
        return self

    def load(self):
        return self

    def __getitem__(self, xy):
        x, y = xy
        return 0 if self._px[y][x] else 255


def write_preview(path, scale=4):
    px = draw()
    w = SIZE * scale
    raw = bytearray()
    for y in range(w):
        raw.append(0)
        raw.extend(0 if px[y // scale][x // scale] else 255 for x in range(w))

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, w, 8, 0, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(bytes(raw), 9)) + chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(png)


if __name__ == "__main__":
    out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "icon-preview.png")
    write_preview(out)
    print(out)
