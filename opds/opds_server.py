#!/usr/bin/env python3
"""A tiny OPDS 1.2 catalog for a folder of ebooks, newest first.

Point it at the folder Shelfmark saves books to and add http://<host>:8085/opds as an OPDS
catalog on the e-reader. Standard library only; see docs/opds.md for the Docker Compose setup.

Environment:
  BOOKS_DIR      folder to serve, searched recursively       (default /books)
  OPDS_PORT      port to listen on                           (default 8085)
  OPDS_TITLE     catalog title                               (default Shelfmark)
  OPDS_USER      } HTTP basic auth, enabled when OPDS_PASSWORD is set
  OPDS_PASSWORD  }
  EXTENSIONS     comma-separated extensions to list          (default .epub,.txt,.pdf)
"""
import base64
import hmac
import html
import os
import re
import sys
import time
import urllib.parse
import zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

BOOKS_DIR = os.environ.get("BOOKS_DIR", "/books")
OPDS_PORT = int(os.environ.get("OPDS_PORT", "8085"))
OPDS_TITLE = os.environ.get("OPDS_TITLE", "Shelfmark")
OPDS_USER = os.environ.get("OPDS_USER", "")
OPDS_PASSWORD = os.environ.get("OPDS_PASSWORD", "")
EXTENSIONS = tuple(
    e.strip().lower()
    for e in os.environ.get("EXTENSIONS", ".epub,.txt,.pdf").split(",")
    if e.strip()
)

MIME = {
    ".epub": "application/epub+zip",
    ".txt": "text/plain",
    ".pdf": "application/pdf",
}
FEED_TYPE = "application/atom+xml;profile=opds-catalog;kind=acquisition"


def log(msg):
    print(time.strftime("%Y-%m-%d %H:%M:%S"), msg, flush=True)


def list_books():
    """[(relative path, absolute path, stat)] for every book in BOOKS_DIR."""
    out = []
    for root, dirs, files in os.walk(BOOKS_DIR):
        dirs[:] = [d for d in dirs if not d.startswith(".")]
        for name in files:
            if name.startswith(".") or not name.lower().endswith(EXTENSIONS):
                continue
            path = os.path.join(root, name)
            try:
                out.append((os.path.relpath(path, BOOKS_DIR), path, os.stat(path)))
            except OSError:
                continue
    return out


_meta_cache = {}


def metadata(rel, path, st):
    """(title, author) read from the EPUB, else guessed from an "Author - Title" file name."""
    key = (rel, st.st_size, int(st.st_mtime))
    if key in _meta_cache:
        return _meta_cache[key]
    stem = os.path.splitext(os.path.basename(rel))[0]
    author, _, title = stem.partition(" - ")
    if not title:
        author, title = "", stem
    if path.lower().endswith(".epub"):
        try:
            with zipfile.ZipFile(path) as z:
                container = z.read("META-INF/container.xml").decode("utf-8", "replace")
                opf = re.search(r'full-path="([^"]+)"', container).group(1)
                xml = z.read(opf).decode("utf-8", "replace")
            t = re.search(r"<dc:title[^>]*>(.*?)</dc:title>", xml, re.S)
            a = re.search(r"<dc:creator[^>]*>(.*?)</dc:creator>", xml, re.S)
            if t and t.group(1).strip():
                title = html.unescape(re.sub(r"<[^>]+>", "", t.group(1))).strip()
            if a and a.group(1).strip():
                author = html.unescape(re.sub(r"<[^>]+>", "", a.group(1))).strip()
        except Exception:  # a damaged EPUB still gets listed under its file name
            pass
    _meta_cache[key] = (title, author)
    return title, author


def iso(ts):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(ts))


def build_feed():
    books = sorted(list_books(), key=lambda b: b[2].st_mtime, reverse=True)
    x = html.escape
    parts = [
        '<?xml version="1.0" encoding="UTF-8"?>',
        '<feed xmlns="http://www.w3.org/2005/Atom" '
        'xmlns:dc="http://purl.org/dc/terms/" xmlns:opds="http://opds-spec.org/2010/catalog">',
        "<id>urn:shelfmark-xteink:catalog</id>",
        f"<title>{x(OPDS_TITLE)}</title>",
        f"<updated>{iso(books[0][2].st_mtime if books else time.time())}</updated>",
        "<author><name>shelfmark-xteink</name></author>",
        f'<link rel="self" href="/opds" type="{FEED_TYPE}"/>',
        f'<link rel="start" href="/opds" type="{FEED_TYPE}"/>',
    ]
    for rel, path, st in books:
        title, author = metadata(rel, path, st)
        ext = os.path.splitext(rel)[1].lower()
        href = "/download/" + urllib.parse.quote(rel.replace(os.sep, "/"))
        parts.append(
            "<entry>"
            f"<title>{x(title)}</title>"
            f"<id>urn:shelfmark-xteink:{x(urllib.parse.quote(rel))}</id>"
            f"<updated>{iso(st.st_mtime)}</updated>"
            + (f"<author><name>{x(author)}</name></author>" if author else "")
            + f'<content type="text">{x(author + " — " if author else "")}{st.st_size // 1024} KB</content>'
            f'<link rel="http://opds-spec.org/acquisition" href="{x(href)}" '
            f'type="{MIME.get(ext, "application/octet-stream")}" length="{st.st_size}"/>'
            "</entry>"
        )
    parts.append("</feed>")
    return "\n".join(parts).encode("utf-8")


class Handler(BaseHTTPRequestHandler):
    server_version = "shelfmark-xteink-opds"
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        log(f"{self.client_address[0]} " + fmt % args)

    def authorized(self):
        if not OPDS_PASSWORD:
            return True
        header = self.headers.get("Authorization", "")
        if header.lower().startswith("basic "):
            try:
                user, _, pw = base64.b64decode(header[6:]).decode("utf-8").partition(":")
                if hmac.compare_digest(user, OPDS_USER) and hmac.compare_digest(pw, OPDS_PASSWORD):
                    return True
            except Exception:
                pass
        self.send_response(401)
        self.send_header("WWW-Authenticate", 'Basic realm="OPDS"')
        self.send_header("Content-Length", "0")
        self.end_headers()
        return False

    def simple(self, code, body, ctype="text/plain; charset=utf-8"):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        if not self.authorized():
            return
        path = urllib.parse.unquote(urllib.parse.urlparse(self.path).path)
        if path.rstrip("/") in ("", "/opds"):
            return self.simple(200, build_feed(), FEED_TYPE + ";charset=utf-8")
        if path.startswith("/download/"):
            base = os.path.realpath(BOOKS_DIR)
            full = os.path.realpath(os.path.join(base, path[len("/download/"):]))
            # only files inside BOOKS_DIR with a listed extension are served
            if (
                os.path.commonpath([base, full]) != base
                or not os.path.isfile(full)
                or not full.lower().endswith(EXTENSIONS)
            ):
                return self.simple(404, b"not found")
            ext = os.path.splitext(full)[1].lower()
            name = os.path.basename(full)
            ascii_name = name.encode("ascii", "replace").decode().replace('"', "'")
            self.send_response(200)
            self.send_header("Content-Type", MIME.get(ext, "application/octet-stream"))
            self.send_header("Content-Length", str(os.path.getsize(full)))
            self.send_header(
                "Content-Disposition",
                f"attachment; filename=\"{ascii_name}\"; filename*=UTF-8''{urllib.parse.quote(name)}",
            )
            self.end_headers()
            if self.command != "HEAD":
                with open(full, "rb") as f:
                    while chunk := f.read(65536):
                        self.wfile.write(chunk)
            return
        self.simple(404, b"not found")


def main():
    server = ThreadingHTTPServer(("0.0.0.0", OPDS_PORT), Handler)
    server.daemon_threads = True
    auth = "with basic auth" if OPDS_PASSWORD else "without authentication"
    log(f"serving {len(list_books())} book(s) from {BOOKS_DIR} on port {OPDS_PORT}, path /opds ({auth})")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    sys.exit(main())
