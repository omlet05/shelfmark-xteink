#!/usr/bin/env python3
"""A tiny OPDS 1.2 catalog for a folder of ebooks, newest first, with an optional push.

Point it at the folder Shelfmark saves books to and add http://<host>:8085/opds as an OPDS
catalog on the e-reader. Standard library only; see docs/opds.md for the Docker Compose setup.

Optional automatic push (PUSH=1): while the reader shows its "File Transfer" screen, its own
web server is reachable; the reader is detected and the books it does not have yet are
uploaded to it. Experimental: written for CrossPoint and for what the stock firmware was
assumed to offer; not confirmed on a real reader (see docs/opds.md).

Environment:
  BOOKS_DIR      folder to serve, searched recursively       (default /books)
  OPDS_PORT      port to listen on                           (default 8085)
  OPDS_TITLE     catalog title                               (default Shelfmark)
  OPDS_USER      } HTTP basic auth, enabled when OPDS_PASSWORD is set
  OPDS_PASSWORD  }
  EXTENSIONS     comma-separated extensions to list          (default .epub,.txt,.pdf)

Push (all optional):
  PUSH           1 to enable the automatic push              (default 0)
  READER_HOST    fixed IP address of the reader
  SCAN_SUBNET    network to scan for the reader, e.g. 192.168.1.0/24
  DEST_DIR       folder on the reader's SD card              (default /Pushed Books)
  STATE_FILE     where the list of sent books is kept        (default /state/state.json)
  SETTLE_SECONDS age a file must reach before it is sent     (default 30)
  POLL_SECONDS   pause between two checks                    (default 15)
  SCAN_INTERVAL  minimum time between two network scans      (default 45)
  READER_PORT    port of the reader's web server             (default 80)
"""
import base64
import concurrent.futures
import hmac
import html
import http.client
import ipaddress
import json
import os
import re
import socket
import sys
import threading
import time
import urllib.parse
import uuid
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

PUSH = os.environ.get("PUSH", "0").lower() not in ("0", "false", "no", "")
READER_HOST = os.environ.get("READER_HOST", "")
READER_PORT = int(os.environ.get("READER_PORT", "80"))
SCAN_SUBNET = os.environ.get("SCAN_SUBNET", "")
DEST_DIR = "/" + os.environ.get("DEST_DIR", "/Pushed Books").strip("/")
STATE_FILE = os.environ.get("STATE_FILE", "/state/state.json")
SETTLE_SECONDS = int(os.environ.get("SETTLE_SECONDS", "30"))
POLL_SECONDS = int(os.environ.get("POLL_SECONDS", "15"))
SCAN_INTERVAL = int(os.environ.get("SCAN_INTERVAL", "45"))
DISCOVERY_PORT = int(os.environ.get("DISCOVERY_PORT", "8134"))
BROADCASTS = [a for a in os.environ.get("BROADCASTS", "255.255.255.255").split(",") if a]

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


# --- Automatic push ---------------------------------------------------------------------


def signature(st):
    return f"{st.st_size}:{int(st.st_mtime)}"


def load_state():
    try:
        with open(STATE_FILE, encoding="utf-8") as f:
            data = json.load(f)
        data.setdefault("sent", {})
        return data
    except (OSError, ValueError):
        return {"sent": {}}


def save_state(state):
    tmp = STATE_FILE + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(state, f, ensure_ascii=False, indent=1)
    os.replace(tmp, STATE_FILE)


def pending_books(state):
    """Books not sent yet, leaving out files that may still be written."""
    now = time.time()
    return sorted(
        (rel, path, st)
        for rel, path, st in list_books()
        if now - st.st_mtime >= SETTLE_SECONDS and state["sent"].get(rel) != signature(st)
    )


def request(host, method, url, body=None, headers=None, timeout=15):
    conn = http.client.HTTPConnection(host, READER_PORT, timeout=timeout)
    try:
        conn.request(method, url, body=body, headers=headers or {})
        resp = conn.getresponse()
        return resp.status, resp.read().decode("utf-8", "replace")
    finally:
        conn.close()


def identify(host, timeout=3):
    """'stock', 'crosspoint' or None, depending on what answers on this host."""
    try:
        status, body = request(host, "GET", "/status", timeout=timeout)
        if status == 200:
            info = json.loads(body)
            if isinstance(info, dict) and "version" in info and (
                "totalBytes" in info or "device_type" in info or "sd" in info
            ):
                return "stock"
    except (OSError, ValueError, http.client.HTTPException):
        pass
    try:
        status, body = request(host, "GET", "/api/status", timeout=timeout)
        if status == 200 and "crosspoint" in body.lower():
            return "crosspoint"
    except (OSError, http.client.HTTPException):
        pass
    return None


def port_open(ip):
    try:
        socket.create_connection((ip, READER_PORT), timeout=0.6).close()
        return ip
    except OSError:
        return None


_last_scan = 0.0


def discover(state):
    """(host, firmware) when the reader is on its File Transfer screen, else None."""
    for host in filter(None, [READER_HOST, state.get("reader")]):
        if port_open(host):
            kind = identify(host)
            if kind:
                return host, kind
    # CrossPoint answers a UDP broadcast
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        s.settimeout(1.5)
        try:
            for addr in BROADCASTS:
                try:
                    s.sendto(b"hello", (addr.strip(), DISCOVERY_PORT))
                except OSError:
                    pass
            data, peer = s.recvfrom(256)
            if data.lower().startswith(b"crosspoint"):
                return peer[0], "crosspoint"
        except socket.timeout:
            pass
        finally:
            s.close()
    except OSError:
        pass
    # the stock firmware does not announce itself: scan the network
    global _last_scan
    if SCAN_SUBNET and time.time() - _last_scan >= SCAN_INTERVAL:
        _last_scan = time.time()
        hosts = [str(h) for h in ipaddress.ip_network(SCAN_SUBNET, strict=False).hosts()]
        with concurrent.futures.ThreadPoolExecutor(64) as pool:
            alive = [ip for ip in pool.map(port_open, hosts) if ip]
        for ip in alive:
            kind = identify(ip, timeout=2)
            if kind:
                return ip, kind
    return None


def multipart_post(host, url, field, filename, path):
    boundary = "----shelfmarkxteink" + uuid.uuid4().hex
    head = (
        f"--{boundary}\r\n"
        f'Content-Disposition: form-data; name="{field}"; filename="{filename}"\r\n'
        "Content-Type: application/octet-stream\r\n\r\n"
    ).encode("utf-8")
    tail = f"\r\n--{boundary}--\r\n".encode()
    conn = http.client.HTTPConnection(host, READER_PORT, timeout=300)
    try:
        conn.putrequest("POST", url)
        conn.putheader("Content-Type", f"multipart/form-data; boundary={boundary}")
        conn.putheader("Content-Length", str(len(head) + os.path.getsize(path) + len(tail)))
        conn.endheaders()
        conn.send(head)
        with open(path, "rb") as f:
            while chunk := f.read(8192):
                conn.send(chunk)
        conn.send(tail)
        resp = conn.getresponse()
        return resp.status, resp.read().decode("utf-8", "replace").strip()
    finally:
        conn.close()


FORM = {"Content-Type": "application/x-www-form-urlencoded"}


class Stock:
    """Stock Xteink firmware: the web server of the File Transfer screen."""

    def __init__(self, host):
        self.host = host

    def listing(self):
        status, body = request(self.host, "GET", "/list?dir=" + urllib.parse.quote(DEST_DIR))
        if status != 200:
            return None
        try:
            return {e["name"].rsplit("/", 1)[-1]: int(e.get("size") or 0)
                    for e in json.loads(body) if e.get("type") == "file"}
        except (ValueError, TypeError, KeyError, AttributeError):
            return None

    def ensure_dest(self):
        if DEST_DIR != "/" and self.listing() is None:
            request(self.host, "PUT", "/edit",
                    urllib.parse.urlencode({"path": DEST_DIR + "/"}), FORM)

    def upload(self, path, name):
        dest = DEST_DIR.rstrip("/") + "/" + name
        status, body = multipart_post(self.host, "/edit", "data", dest, path)
        if status != 200:
            return False, f"HTTP {status} {body[:150]}"
        # the firmware answers 200 with no body: check the folder listing
        time.sleep(1)
        size = (self.listing() or {}).get(name)
        if size == os.path.getsize(path):
            return True, "verified on the reader"
        return False, f"missing or incomplete after upload (size seen: {size})"


class CrossPoint:
    """CrossPoint firmware."""

    def __init__(self, host):
        self.host = host

    def listing(self):
        status, body = request(self.host, "GET", "/api/files?path=" + urllib.parse.quote(DEST_DIR))
        if status != 200:
            return None
        try:
            return {e["name"]: int(e.get("size") or 0)
                    for e in json.loads(body) if not e.get("isDirectory")}
        except (ValueError, TypeError, KeyError):
            return None

    def ensure_dest(self):
        if DEST_DIR != "/":
            parent, name = os.path.split(DEST_DIR)
            request(self.host, "POST", "/mkdir",
                    urllib.parse.urlencode({"name": name, "path": parent or "/"}), FORM)

    def upload(self, path, name):
        status, body = multipart_post(
            self.host, "/upload?path=" + urllib.parse.quote(DEST_DIR), "file", name, path
        )
        ok = status == 200 or "already exists" in body.lower()
        return ok, f"HTTP {status} {body[:150]}"


def push_books(host, kind, state):
    todo = pending_books(state)
    if not todo:
        return
    reader = Stock(host) if kind == "stock" else CrossPoint(host)
    reader.ensure_dest()
    existing = reader.listing() or {}
    for rel, path, st in todo:
        name = os.path.basename(path).replace('"', "'")
        if name in existing:
            log(f"already on the reader: {name}")
            ok = True
        else:
            log(f"sending: {name} ({st.st_size // 1024} KB)")
            ok, detail = reader.upload(path, name)
            log(f"  {'ok' if ok else 'FAILED'}: {detail}")
        if ok:
            state["sent"][rel] = signature(st)
            save_state(state)


def push_loop():
    state = load_state()
    online = False
    while True:
        try:
            found = discover(state) if pending_books(state) else None
            if found:
                host, kind = found
                if not online:
                    log(f"reader found at {host} ({kind} firmware)")
                online = True
                if state.get("reader") != host:
                    state["reader"] = host
                    save_state(state)
                push_books(host, kind, state)
            else:
                online = False
        except Exception as e:  # the reader can go away at any moment
            log(f"error: {e!r}")
            online = False
        time.sleep(POLL_SECONDS)


def main():
    server = ThreadingHTTPServer(("0.0.0.0", OPDS_PORT), Handler)
    server.daemon_threads = True
    auth = "with basic auth" if OPDS_PASSWORD else "without authentication"
    log(f"serving {len(list_books())} book(s) from {BOOKS_DIR} on port {OPDS_PORT}, path /opds ({auth})")
    if PUSH:
        where = READER_HOST or (f"scanning {SCAN_SUBNET}" if SCAN_SUBNET else "CrossPoint discovery only")
        log(f"automatic push enabled, to {DEST_DIR} on the reader ({where})")
        threading.Thread(target=push_loop, daemon=True).start()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    sys.exit(main())
