<p align="center">
  <img src="icon-preview.png" width="96" alt="Shelfmark for Xteink icon">
</p>

<h1 align="center">Shelfmark for Xteink</h1>

<p align="center">
  Search, download and read books from your own
  <a href="https://github.com/calibrain/shelfmark">Shelfmark</a> server, straight from an
  Xteink X4 Pro e-reader.
</p>

<p align="center">
  <a href="https://github.com/omlet05/shelfmark-xteink/actions/workflows/build.yml"><img src="https://github.com/omlet05/shelfmark-xteink/actions/workflows/build.yml/badge.svg?branch=main" alt="Build status"></a>
  <a href="https://github.com/omlet05/shelfmark-xteink/releases/latest"><img src="https://img.shields.io/github/v/release/omlet05/shelfmark-xteink?sort=date&label=release" alt="Latest release"></a>
  <a href="https://github.com/omlet05/shelfmark-xteink/releases/latest"><img src="https://img.shields.io/github/release-date/omlet05/shelfmark-xteink?label=released" alt="Release date"></a>
  <a href="https://github.com/omlet05/shelfmark-xteink/releases"><img src="https://img.shields.io/github/downloads/omlet05/shelfmark-xteink/total?label=downloads" alt="Downloads"></a>
  <a href="https://github.com/omlet05/shelfmark-xteink/commits/main"><img src="https://img.shields.io/github/last-commit/omlet05/shelfmark-xteink" alt="Last commit"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/omlet05/shelfmark-xteink" alt="License"></a>
</p>

---

An **Ink App** for the stock Xteink firmware. It talks directly to the Shelfmark web API over
Wi-Fi: no relay, no companion service, no phone.

## Features

- **Search** the catalog by title or author, with localized titles when available
- **Pick a release**: format, size, language and seeders for each one, with a button to
  switch between the release sources configured on your server
- **Queue a download** on the server and follow it in the **Queue** screen
- **Downloaded books**: fetch a finished book onto the reader; it lands in `Pushed Books`
  and shows up in the library
- **Book language** filter for searches, in any of the languages below
- **Interface in 21 languages**, following the reader's system language unless you choose
  one in the settings
- Session is kept between launches; the app signs in again by itself when it expires

## Requirements

| | |
|---|---|
| Reader | Xteink X4 Pro, stock firmware with Ink Apps (app API 2.31 or newer; developed on 2.41) |
| Network | 2.4 GHz Wi-Fi, with the reader able to reach your server |
| Server | [Shelfmark](https://github.com/calibrain/shelfmark) with the built-in username/password login |
| Server address | `http://` or `https://`; a valid certificate is needed for HTTPS |

Other login methods (OIDC, proxy auth) are not supported.

## Install

1. Download `shelfmark.xtapp` from the
   [latest release](https://github.com/omlet05/shelfmark-xteink/releases/latest).
2. Copy it to the root of the reader's SD card (USB, or the reader's file transfer).
3. On the reader, open **All files**, tap `shelfmark.xtapp` and confirm the installation.
4. Start **Shelfmark** from the apps screen.

To update, install the newer `.xtapp` the same way; settings are kept.

## First run

Open **Settings** in the app and fill in:

| Setting | Example |
|---|---|
| Server address | `https://shelfmark.example.org` or `http://192.168.1.10:8084` |
| Username / password | your Shelfmark account |
| Book language | Server setting, or one of the supported languages |
| Interface language | Automatic, or one of the supported languages |

Then tap **Test connection**. Shelfmark locks an account for 30 minutes after 10 failed
logins, so the app never retries a refused password on its own.

## Languages

English, Français, Deutsch, Español, Italiano, Português, Nederlands, Polski, Čeština, Magyar,
Ελληνικά, Русский, Türkçe, Tiếng Việt, Bahasa Indonesia, Bahasa Melayu, ไทย, 日本語, 한국어,
简体中文, 繁體中文.

Only English and French were written by a speaker of the language; the others are machine
translations. Corrections are welcome: see [Adding a language](#adding-a-language).

## Limits

- The app can save files of **up to 8 MB**, a limit of the Ink App platform. For bigger books,
  use the reader's OPDS client (see below).
- A release search waits up to 60 seconds for one source at a time; slow indexers may time
  out. Use the source button to try another one.
- The Ink App API is not published by Xteink; this app relies on community documentation and
  may need changes after a firmware update.

## Bigger books: a self-hosted OPDS catalog

The reader has a built-in OPDS client without the 8 MB limit. Shelfmark has no OPDS feed, so
this repository ships a tiny one that serves the folder Shelfmark downloads to. It also has an
experimental mode that pushes new books to readers whose firmware offers a local Wi-Fi file
transfer (not confirmed on the stock X4 Pro firmware).

- **[How to run the OPDS catalog with Docker Compose](docs/opds.md)**
- [Experimental: automatic push](docs/opds.md#automatic-push-to-the-reader)

## Build from source

Python 3.10 or newer.

```bash
pip install -r requirements.txt
```

```bash
python build.py
```

The package is written to `dist/shelfmark.xtapp`.

### Tests

The tests run the Lua code against a fake Shelfmark server.

```bash
pip install -r requirements-dev.txt
```

```bash
python tools/lualint55.py app/index.lua
```

```bash
python tests/test_app.py
```

### Releases

Every push to `main` that touches the app or its build tooling runs
[the build workflow](.github/workflows/build.yml): lint, tests, package, then a GitHub release
tagged `v<version>` with the `.xtapp` attached. If that tag already exists, the build number
is appended (`v0.4.0-b12`). To publish a new version, change it in both `app/manifest.json`
and `VERSION` in `app/index.lua` (the build fails if the two differ), and describe it in a new
section of [CHANGELOG.md](CHANGELOG.md), which becomes the release notes.

## Repository layout

| Path | Contents |
|---|---|
| `app/` | The Ink App: `index.lua` and `manifest.json` |
| `build.py`, `icon.py` | Build script and the procedurally drawn icon |
| `xtpack.py`, `tools/` | Vendored packaging and lint tools (see credits) |
| `tests/` | Test suite with a fake Shelfmark server |
| `opds/`, `docs/opds.md` | Standalone OPDS catalog and its guide |

## Adding a language

Each language is a block of `key=value` lines in the `TEXT` table at the top of
`app/index.lua`. To fix a translation, edit its line. To add a language, copy the `en` block
under a new language code, translate the values (keep `{1}`, `{2}` placeholders), and add the
code to `UI_ORDER` and its name to `LANG_NAMES`.

## Credits

- [Shelfmark](https://github.com/calibrain/shelfmark) by calibrain
- [touch-licorice-apps](https://github.com/omer-faruq-xteink/touch-licorice-apps): community
  documentation of the Ink App platform, and the packaging and lint tools vendored here under
  the MIT license (`xtpack.py`, `tools/`; licenses in `tools/`)

This project is not affiliated with Xteink or with Shelfmark.

## Support

If you'd like to support this project:

[![ko-fi](https://www.ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/omlet05)

## License

[MIT](LICENSE). The vendored tools keep their own MIT licenses, found in `tools/`.
