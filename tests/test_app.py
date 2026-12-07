"""Off-device tests: load app/index.lua in Lua (lupa) with a stub ctx and a fake Shelfmark
server, then walk through sign-in -> search -> releases -> queue -> fetch.

    pip install lupa
    python tests/test_app.py

Most tests run the French interface (the stub reports a French system); one checks English.
"""
import json
import os
import sys

from lupa import lua54

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.join(HERE, "..", "app", "index.lua")

STUBS = r"""
drawn, store, inputs, confirms, toasts, sent = {}, {}, {}, {}, {}, {}
commands = 0
fake_ms = 100000
local gmt = {}
gmt.__index = function(_, k) return function(self, ...)
  assert(self == gg, 'method call expected for g.' .. k)
  commands = commands + 1
  if k == 'text' then local x, y, s = ...; assert(type(s) == 'string', 'text is not a string'); drawn[#drawn + 1] = { s = s, x = x, y = y } end
end end
gg = setmetatable({}, gmt)
local function M(t)
  local out = {}
  for k, f in pairs(t) do
    if type(f) == 'function' then out[k] = function(self, ...) assert(self == out, 'method call expected for ' .. k); return f(...) end
    else out[k] = f end
  end
  return out
end
local function font(lh) local f = M({ measure = function(s) return (utf8.len(s) or #s) * 10 end }); f.line_height = lh; return f end
NULL = setmetatable({}, { __tostring = function() return 'null' end })
ctx = {
  invalidate = function() end,
  gc = function() end,
  screen = { width = 480, height = 800 },
  storage = M({ write = function(n, d) store[n] = d; return true end,
                read = function(n) if store[n] then return store[n] end return nil, 'not_found' end }),
  files = M({ exists = function(n) return false end, remove = function(n) end }),
  api = { major = 2, minor = 41 },
  i18n = { locale = LOCALE },
  fonts = { small = font(20), medium = font(24), large = font(30) },
  input = M({ text = function(opts, fn) inputs[#inputs + 1] = { opts = opts, fn = fn } end }),
  dialog = M({ confirm = function(opts, fn) confirms[#confirms + 1] = { opts = opts, fn = fn } end,
               toast = function(s) toasts[#toasts + 1] = s end }),
  clock = M({ millis = function() return fake_ms end }),
  json = M({ encode = function(v) return py_encode(v) end, decode = function(s) return py_decode(s) end }),
  net = M({ keep_wifi = function(ms) assert(type(ms) == 'number') end,
            request = function(opts, fn)
              assert(opts.method == 'GET' or opts.method == 'POST', 'only GET and POST answer on the reader')
              sent[#sent + 1] = opts
              local resp = py_server(opts)
              fn(ctx, resp)
              return { cancel = function() end }
            end }),
}
"""


class Server:
    """Fake Shelfmark: cookie session, search, releases, queue, history, file download."""

    def __init__(self):
        self.log = []
        self.queued = []
        self.saved = []
        self.send_cookie = True
        self.accept_cookie = True

    def handle(self, lua, opts):
        url, method = opts["url"], opts["method"]
        headers = dict(opts["headers"].items()) if opts["headers"] else {}
        path = url.split("://", 1)[1].split("/", 1)[1]
        path = "/" + path
        self.log.append((method, path))
        authed = self.accept_cookie and headers.get("Cookie") == "shelfmark_session=abc123"

        def reply(code, obj, extra=None):
            h = {"content-type": "application/json"}
            h.update(extra or {})
            return lua.table_from({"status": code, "body": json.dumps(obj), "headers": lua.table_from(h)})

        if path == "/api/auth/login":
            body = json.loads(opts["body"])
            assert headers.get("Content-Type") == "application/json"
            if body.get("username") == "omlet" and body.get("password") == "secret":
                extra = {"Set-Cookie": "shelfmark_session=abc123; HttpOnly; Path=/; SameSite=Lax"} if self.send_cookie else {}
                return reply(200, {"success": True}, extra)
            return reply(401, {"error": "Invalid username or password"})
        if path == "/api/auth/check":
            return reply(200, {"authenticated": authed, "username": "omlet" if authed else None})
        if not authed:
            return reply(401, {"error": "Unauthorized"})
        if path.startswith("/api/metadata/search"):
            assert "query=Le%20probl%C3%A8me%20%C3%A0%203%20corps" in path, path
            books = [
                {"provider": "hardcover", "provider_id": str(i), "title": f"Livre numéro {i} à l'école",
                 "authors": ["Liu Cixin", "Autre"], "publish_year": 2008 + i, "subtitle": None,
                 "series_name": "Trilogie" if i == 1 else None, "series_position": 1.0,
                 "search_title": None, "search_author": "Liu Cixin", "language": None,
                 "description": "x" * 500, "genres": [], "source_url": "https://exemple/b"}
                for i in range(1, 15)
            ]
            return reply(200, {"books": books, "page": 1, "total_found": 14, "has_more": False})
        if path == "/api/config":
            return reply(200, {"default_release_source": "prowlarr", "search_mode": "universal"})
        if path == "/api/release-sources":
            return reply(200, [
                {"name": "direct_download", "display_name": "Anna's Archive", "enabled": True,
                 "supported_content_types": ["ebook"]},
                {"name": "prowlarr", "display_name": "Prowlarr", "enabled": True,
                 "supported_content_types": ["ebook", "audiobook"]},
                {"name": "irc", "display_name": "IRC", "enabled": False, "supported_content_types": ["ebook"]},
            ])
        if path.startswith("/api/releases?"):
            assert "provider=hardcover" in path and "book_id=1" in path and "author=Liu%20Cixin" in path, path
            assert path.endswith("&source=prowlarr"), path
            assert "languages=" not in path, "with no book language set, the server decides"
            rels = [
                {"source": "prowlarr", "source_id": "pdf1", "title": "Liu Cixin - Livre [PDF]", "format": "pdf",
                 "size": "9.1 MB", "language": "fr", "indexer": "Indexeur A", "seeders": 3, "extra": {},
                 "download_url": "magnet:?xt=1", "info_url": None, "content_type": "ebook"},
                {"source": "prowlarr", "source_id": "epub1", "title": "Liu Cixin - Livre [EPUB]", "format": "epub",
                 "size": "1.2 MB", "language": "fr", "indexer": "Indexeur B", "seeders": 12,
                 "extra": {"guid": "g-1", "tags": ["a", "b"]}, "download_url": "magnet:?xt=2",
                 "info_url": "https://exemple/i", "content_type": "ebook"},
            ]
            return reply(200, {"releases": rels, "sources_searched": ["prowlarr"], "column_config": {"x": 1}})
        if path == "/api/releases/download":
            self.queued.append(json.loads(opts["body"]))
            return reply(200, {"status": "queued", "priority": 0})
        if path.startswith("/api/activity/history"):
            return reply(200, [{"item_type": "download", "final_status": "complete", "source_id": "h1",
                                "snapshot": {"kind": "download", "download": {
                                    "id": "h1", "title": "L'Été à l'île", "author": "Zoé Ñ", "format": "epub",
                                    "size": "350 KB", "download_path": "/books/ete.epub", "added_time": 1.0}}}])
        if path.startswith("/api/localdownload"):
            assert opts["save"]["to"] == "files", "the book must be written straight to the card"
            self.saved.append((path, opts["save"]["name"]))
            return lua.table_from({"status": 200, "saved": True, "headers": lua.table_from({})})
        if path == "/api/activity/snapshot":
            return reply(200, {"requests": [], "dismissed": [], "status": {
                "queued": {},
                "downloading": {"t1": {"id": "t1", "title": "Livre numéro 1 à l'école", "author": "Liu Cixin",
                                       "format": "epub", "size": "1.2 MB", "progress": 42.5, "status": "downloading",
                                       "status_message": None, "added_time": 10.0}},
                "complete": {"t0": {"id": "t0", "title": "Ancien livre", "author": None, "format": "epub",
                                    "size": "9.5 MB", "progress": 100, "status": "complete",
                                    "status_message": "Terminé", "added_time": 5,
                                    "download_path": "/books/ancien.epub"}},
            }})
        return reply(404, {"error": "Resource not found"})


class App:
    def __init__(self, store=None, locale="fr-FR"):
        self.L = lua54.LuaRuntime(unpack_returned_tuples=True)
        self.L.globals().LOCALE = locale
        self.server = Server()
        g = self.L.globals()
        null = None

        def to_lua(o):
            if o is None:
                return g.NULL
            if isinstance(o, dict):
                return self.L.table_from({k: to_lua(v) for k, v in o.items()})
            if isinstance(o, list):
                return self.L.table_from([to_lua(v) for v in o])
            return o

        def from_lua(o):
            if o == g.NULL:
                return None
            if lua54.lua_type(o) == "table":
                keys = list(o.keys())
                if keys and all(isinstance(k, int) for k in keys):
                    return [from_lua(o[i]) for i in range(1, len(keys) + 1)]
                return {str(k): from_lua(o[k]) for k in keys}
            return o

        g.py_encode = lambda v: json.dumps(from_lua(v))
        g.py_decode = lambda s: to_lua(json.loads(s))
        g.py_server = lambda opts: self.server.handle(self.L, opts)
        self.L.execute(STUBS)
        self.g = g
        for k, v in (store or {}).items():
            g.store[k] = v
        with open(APP, encoding="utf-8") as f:
            self.L.execute(f.read())
        g.on_load(g.ctx)
        self.draw()

    def draw(self):
        self.L.execute("drawn = {}; commands = 0")
        self.g.on_draw(self.g.ctx, self.g.gg)
        assert self.g.commands < 900, f"too many draw commands: {self.g.commands}"
        return [d.s for d in self.g.drawn.values()]

    def tap(self, x, y):
        self.g.on_input(self.g.ctx, self.L.table_from({"type": "pointer", "phase": "down", "x": x, "y": y}))
        self.g.on_input(self.g.ctx, self.L.table_from({"type": "pointer", "phase": "up", "gesture": "tap", "x": x, "y": y}))
        return self.draw()

    def tap_text(self, needle):
        for d in self.g.drawn.values():
            if needle in d.s:
                return self.tap(d.x + 5, d.y + 5)
        raise AssertionError(f"{needle!r} is not on screen: {self.draw()}")

    def key(self, name):
        handled = None
        for phase in ("down", "up"):
            handled = self.g.on_input(self.g.ctx, self.L.table_from({"type": "key", "key": name, "phase": phase}))
        self.g.fake_ms += 1000
        return handled, self.draw()

    def type_text(self, value):
        entry = self.g.inputs[len(self.g.inputs)]
        entry.fn(self.g.ctx, value)
        return self.draw()

    def confirm(self, yes=True):
        entry = self.g.confirms[len(self.g.confirms)]
        entry.fn(self.g.ctx, yes)
        return self.draw()


def has(texts, needle):
    return any(needle in t for t in texts)


def test_first_run_and_full_flow():
    a = App()
    texts = a.draw()
    assert has(texts, "Réglages") and has(texts, "Adresse du serveur"), texts

    a.tap_text("(vide")                      # first empty row: the address
    a.type_text("shelfmark.exemple.org/")
    a.tap_text("(vide")
    a.type_text("omlet")
    a.tap_text("(vide")
    texts = a.type_text("secret")
    assert has(texts, "https://shelfmark.exemple.org"), texts
    assert has(texts, "••••") and not has(texts, "secret"), texts
    assert a.g.store["config.txt"] == "url=https://shelfmark.exemple.org\nuser=omlet\npass=secret\nlang=\nui=\n"

    texts = a.tap_text("Tester la connexion")
    assert has(texts, "Connecté en tant que omlet"), texts
    assert "shelfmark_session=abc123" in a.g.store["session.txt"]

    handled, texts = a.key("back")
    assert handled and has(texts, "Rechercher un livre"), texts
    a.tap_text("Rechercher un livre")
    texts = a.type_text("Le problème à 3 corps")
    assert has(texts, "Livre numéro 1") and has(texts, "Liu Cixin, Autre · 2009") and has(texts, "Série : Trilogie"), texts
    assert has(texts, "1 / 3") and not has(texts, "Livre numéro 7"), texts

    texts = a.tap_text("Suiv.")
    assert has(texts, "2 / 3") and has(texts, "Livre numéro 7"), texts
    _, texts = a.key("left")
    assert has(texts, "1 / 3"), texts

    texts = a.tap_text("Livre numéro 1")
    epub = next(i for i, t in enumerate(texts) if "[EPUB]" in t)
    pdf = next(i for i, t in enumerate(texts) if "[PDF]" in t)
    assert epub < pdf, "EPUB releases come first"
    assert has(texts, "EPUB · 1.2 MB · fr · 12 seeders") and has(texts, "Indexeur B"), texts

    a.tap_text("[EPUB]")
    assert a.g.confirms[1].opts.title == "Télécharger ?"
    texts = a.confirm(True)
    q = a.server.queued
    assert len(q) == 1, q
    assert q[0]["source"] == "prowlarr" and q[0]["source_id"] == "epub1"
    assert q[0]["title"] == "Livre numéro 1 à l'école" and q[0]["author"] == "Liu Cixin"
    assert q[0]["search_mode"] == "universal" and q[0]["content_type"] == "ebook"
    assert q[0]["extra"] == {"guid": "g-1", "tags": ["a", "b"]} and q[0]["format"] == "epub"
    assert "subtitle" not in q[0], "a JSON null must not be sent back"
    assert a.g.toasts[1] == "Ajouté à la file"
    assert has(texts, "File") and has(texts, "téléchargement 42 % · EPUB · 1.2 MB"), texts
    assert texts.index(next(t for t in texts if "Livre numéro 1" in t)) < texts.index("Ancien livre")
    assert has(texts, "terminé")

    handled, texts = a.key("back")
    assert handled and has(texts, "Derniers résultats (14)"), texts
    handled, _ = a.key("back")
    assert not handled, "Back on the home screen is left to the host"


def test_session_reused_and_relogin_on_401():
    store = {"config.txt": "url=http://192.168.0.2:8084\nuser=omlet\npass=secret\n",
             "session.txt": "shelfmark_session=perime\n"}
    a = App(store)
    texts = a.tap_text("File de téléchargement")
    assert has(texts, "téléchargement 42 %"), texts
    paths = [p for _, p in a.server.log]
    assert paths == ["/api/activity/snapshot", "/api/auth/login", "/api/activity/snapshot"], paths


def test_bad_password_is_not_retried():
    a = App({"config.txt": "url=http://h\nuser=omlet\npass=faux\n"})
    texts = a.tap_text("File de téléchargement")
    assert has(texts, "Connexion refusée") and has(texts, "Invalid username"), texts
    assert [p for _, p in a.server.log].count("/api/auth/login") == 1


def test_cookie_problems_are_explained():
    a = App({"config.txt": "url=http://h\nuser=omlet\npass=secret\n"})
    a.server.send_cookie = False
    texts = a.tap_text("File de téléchargement")
    assert has(texts, "aucun cookie de session reçu") and has(texts, "content-type"), texts

    b = App({"config.txt": "url=http://h\nuser=omlet\npass=secret\n"})
    b.server.accept_cookie = False
    texts = b.tap_text("File de téléchargement")
    assert has(texts, "Session refusée après connexion"), texts


def test_library_fetch_to_reader():
    a = App({"config.txt": "url=http://h\nuser=omlet\npass=secret\n"})
    texts = a.tap_text("Livres téléchargés")
    assert has(texts, "Ancien livre") and has(texts, "L'Été à l'île") and has(texts, "Toucher pour récupérer"), texts
    assert not has(texts, "Livre numéro 1"), "a download in progress cannot be fetched"

    texts = a.tap_text("Ancien livre")                  # 9.5 MB: over the limit
    assert has(texts, "Trop gros") and not a.server.saved, texts

    a.tap_text("L'Été à l'île")
    texts = a.confirm(True)
    assert a.server.saved == [("/api/localdownload?id=h1", "Zoe_N_-_L_Ete_a_l_ile.epub")], a.server.saved
    assert has(texts, "Enregistré") and a.g.toasts[1] == "Livre enregistré", texts


def test_interface_language():
    cfg = "url=http://h\nuser=omlet\npass=secret\n"
    en = App({"config.txt": cfg}, locale="en-US")
    texts = en.draw()
    assert has(texts, "Search for a book") and has(texts, "Downloaded books") and has(texts, "Settings"), texts
    texts = en.tap_text("Download queue")
    assert has(texts, "downloading 42 % · EPUB · 1.2 MB") and has(texts, "Refresh"), texts

    other = App({"config.txt": cfg}, locale="de-DE")       # unsupported system language
    assert has(other.draw(), "Settings")

    forced = App({"config.txt": cfg + "ui=fr\n"}, locale="en-US")
    assert has(forced.draw(), "Réglages"), "the language chosen in Settings wins over the system"

    en.key("back")
    en.tap_text("Settings")
    texts = en.tap_text("Automatic (system)")              # cycles to English, then Français
    assert has(texts, "Interface language") and has(texts, "English"), texts
    texts = en.tap_text("English")
    assert has(texts, "Langue de l'interface") and has(texts, "Français"), texts
    assert "ui=fr" in en.g.store["config.txt"]


def test_japanese_and_chinese():
    cfg = "url=http://h\nuser=omlet\npass=secret\n"
    for locale, word in (("ja-JP", "設定"), ("zh-CN", "设置"), ("zh", "设置"), ("zh-TW", "設定"),
                         ("zh-Hant-HK", "下載佇列"), ("zh-Hans-CN", "下载队列")):
        assert has(App({"config.txt": cfg}, locale=locale).draw(), word), locale

    # the first-run hint has no spaces in Japanese: it must be cut into several short lines
    # a long message is cut into several lines that fit the screen
    long = App({"config.txt": cfg}, locale="ja-JP")
    long.server.send_cookie = False
    texts = long.tap_text("ダウンロードキュー")
    assert has(texts, "サインインしましたが") and has(texts, "content-type"), texts
    assert not any("サインインしましたが" in t and "content-type" in t for t in texts), texts
    assert all(len(t) * 10 <= 480 for t in texts), texts

    # Japanese as book language: shown under its own name, kept across restarts
    b = App({"config.txt": cfg + "lang=ja\n"}, locale="en-US")
    texts = b.tap_text("Settings")
    assert has(texts, "日本語"), texts
    b.tap_text("日本語")                              # next book language
    assert "lang=ko" in b.g.store["config.txt"], b.g.store["config.txt"]


def test_every_language():
    cfg = "url=http://h\nuser=omlet\npass=secret\n"
    settings = {"en": "Settings", "fr": "Réglages", "de": "Einstellungen", "es": "Ajustes",
                "it": "Impostazioni", "pt": "Definições", "nl": "Instellingen", "pl": "Ustawienia",
                "cs": "Nastavení", "hu": "Beállítások", "el": "Ρυθμίσεις", "ru": "Настройки",
                "tr": "Ayarlar", "vi": "Cài đặt", "id": "Pengaturan", "ms": "Tetapan",
                "th": "การตั้งค่า", "ja": "設定", "ko": "설정", "zh": "设置", "zh-TW": "設定"}
    for code, word in settings.items():
        # chosen in Settings
        a = App({"config.txt": cfg + f"ui={code}\n"}, locale="en-US")
        assert has(a.draw(), word), code
        texts = a.tap_text(word)                        # the settings screen draws in that language
        assert all("=" not in t or "http" in t for t in texts), (code, texts)
        handled, texts = a.key("back")
        assert has(texts, word), code
        # followed from the system language
        if code != "zh-TW":
            assert has(App({"config.txt": cfg}, locale=code + "-XX").draw(), word), code

    # the button cycles through every language and comes back to automatic
    a = App({"config.txt": cfg}, locale="en-US")
    a.tap_text("Settings")
    names = {"en": "English", "fr": "Français", "de": "Deutsch", "es": "Español", "it": "Italiano",
             "pt": "Português", "nl": "Nederlands", "pl": "Polski", "cs": "Čeština", "hu": "Magyar",
             "el": "Ελληνικά", "ru": "Русский", "tr": "Türkçe", "vi": "Tiếng Việt",
             "id": "Bahasa Indonesia", "ms": "Bahasa Melayu", "th": "ไทย", "ja": "日本語",
             "ko": "한국어", "zh": "简体中文", "zh-TW": "繁體中文"}
    seen, label = [], "Automatic (system)"
    for _ in range(len(settings)):
        a.tap_text(label)
        seen.append(a.g.store["config.txt"].split("ui=")[1].strip())
        label = names[seen[-1]]
    assert sorted(seen) == sorted(settings), seen
    a.tap_text(label)
    assert a.g.store["config.txt"].endswith("ui=\n"), "back to automatic"


if __name__ == "__main__":
    failed = 0
    for name, fn in sorted(globals().items()):
        if name.startswith("test_") and callable(fn):
            try:
                fn()
                print("ok   ", name)
            except Exception as e:  # noqa: BLE001
                failed += 1
                print("FAIL ", name, "->", repr(e))
    sys.exit(1 if failed else 0)
