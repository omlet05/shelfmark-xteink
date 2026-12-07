# Changelog

Each section becomes the "Changes" part of the matching GitHub release
(see `tools/release_notes.py`).

## 0.6.0

- 16 more interface languages, 21 in total: German, Spanish, Italian, Portuguese, Dutch,
  Polish, Czech, Hungarian, Greek, Russian, Turkish, Vietnamese, Indonesian, Malay, Thai and
  Korean join English, French, Japanese and Chinese
- The book language setting offers the same languages, shown under their own names
- Translations are parsed only for the language in use, to keep memory use low

## 0.5.0

- New interface languages: Japanese, Simplified Chinese and Traditional Chinese, in addition
  to English and French. These are the firmware languages Xteink lists for the X4 Pro
- The book language setting also offers Japanese and Chinese
- Long messages now wrap correctly in languages written without spaces
- OPDS service: optional, experimental automatic push (`PUSH=1`) that uploads new books to the reader while
  its File Transfer screen is open; see `docs/opds.md`

## 0.4.0

- The interface is now in English, with a French translation
- The interface language follows the reader's system language, or the new
  **Interface language** setting (Automatic, English, Français)
- File names of fetched books keep more accented letters (Ñ, Ø, ß and others) as plain
  ASCII letters instead of dropping them
- New: a standalone OPDS catalog for the Shelfmark books folder (`opds/`), with a Docker
  Compose guide in `docs/opds.md`, for books above the app's 8 MB limit
- README in English with build and release badges, requirements and build instructions
- `requirements.txt` and `requirements-dev.txt`
- CI: tests now block the release when they fail

## 0.3.0

First public release.

- Sign in to a Shelfmark server with its built-in username/password login; the session is
  kept between launches and renewed automatically
- Search books by title or author, with paging and localized titles
- List the releases of a book from one release source at a time, with a button to switch
  source
- Queue a release for download on the server and follow it in the queue screen
- Downloaded books screen: fetch a finished book (up to 8 MB) onto the reader, saved in
  `Pushed Books`
- Book language setting (any, English, French) used for titles and release searches
- App icon
- Automatic build and release with GitHub Actions
