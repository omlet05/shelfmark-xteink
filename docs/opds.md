# Self-hosted OPDS catalog with Docker Compose

The app fetches books of up to 8 MB. For bigger files, or simply to browse everything
Shelfmark has downloaded, the reader's built-in **OPDS catalog** client is the better tool.
Shelfmark does not ship an OPDS feed, so this repository includes a small one:
[`opds/opds_server.py`](../opds/opds_server.py), a single Python file with no dependencies
that lists a folder of ebooks, newest first. It can also
[push new books to the reader by itself](#automatic-push-to-the-reader).

```
Shelfmark ──writes──▶ books folder ◀──reads── opds_server.py ◀──OPDS── e-reader
```

## 1. Start the catalog

Copy `opds/opds_server.py` next to the compose file that runs Shelfmark and add this service.
The only thing to adapt is the books volume: use the **same host folder** that Shelfmark
mounts as `/books`.

```yaml
services:
  shelfmark:
    image: ghcr.io/calibrain/shelfmark:latest
    volumes:
      - ./shelfmark/config:/config
      - ./shelfmark/books:/books        # <- the folder to share
    # ...

  opds:
    image: python:3.13-alpine
    container_name: shelfmark-opds
    restart: unless-stopped
    user: "1000:1000"                   # the PUID:PGID Shelfmark runs as
    environment:
      PYTHONUNBUFFERED: "1"
      OPDS_TITLE: Shelfmark
    volumes:
      - ./opds_server.py:/app/opds_server.py:ro
      - ./shelfmark/books:/books:ro     # same folder, read-only
    ports:
      - "8085:8085"
    command: python /app/opds_server.py
```

```bash
docker compose up -d opds
```

```bash
docker compose logs opds
```

The log should say how many books it found. A standalone
[`opds/docker-compose.yml`](../opds/docker-compose.yml) is provided as well.

## 2. Check it

```bash
curl http://localhost:8085/opds
```

You should get an Atom feed with one `<entry>` per book. New downloads show up on the next
request; nothing needs restarting.

## 3. Add it on the reader

On the Xteink X4 Pro (stock firmware): open the OPDS catalogs screen, choose **Add catalog**
and enter:

| Field | Value |
|---|---|
| Name | `Shelfmark` |
| URL | `http://<server-ip>:8085/opds` |
| Username / password | only if you set them (see below) |

Books downloaded this way land in the reader's library like any other OPDS download.

## Options

| Variable | Default | Purpose |
|---|---|---|
| `BOOKS_DIR` | `/books` | Folder to serve, searched recursively |
| `OPDS_PORT` | `8085` | Port inside the container |
| `OPDS_TITLE` | `Shelfmark` | Name shown by the reader |
| `OPDS_USER`, `OPDS_PASSWORD` | unset | HTTP basic auth, enabled when the password is set |
| `EXTENSIONS` | `.epub,.txt,.pdf` | File types to list |

Titles and authors are read from each EPUB's metadata, and fall back to an
`Author - Title.epub` file name.

## Automatic push to the reader

> **Experimental.** The push needs a reader firmware whose file transfer screen runs a web
> server on the local network, as [CrossPoint](https://github.com/crosspoint-reader/crosspoint-reader)
> does. It has only been tested against a simulated reader. On an X4 Pro with the **stock
> firmware** it could not be made to work: the "Transfer > Cloud" screen goes through Xteink's
> servers and the reader was never reachable from the server. Use the OPDS catalog there.

With the catalog, the reader fetches books. The same service can also work the other way
round and **send new books to the reader**, with nothing to do on the reader but open one
screen. It is off by default.

How it works: while the reader shows its **File Transfer** screen, it runs a small web server
on the Wi-Fi network. The service looks for it every few seconds, and when it answers, uploads
every book the reader does not have yet into `Pushed Books`. Sent books are remembered, so
each one is sent once.

```
Shelfmark ──writes──▶ books folder ──read by──▶ opds_server.py ──uploads──▶ e-reader
                                                                  (File Transfer screen)
```

Enable it in the service:

```yaml
  opds:
    # ... as above
    environment:
      PYTHONUNBUFFERED: "1"
      OPDS_TITLE: Shelfmark
      PUSH: "1"
      SCAN_SUBNET: 192.168.1.0/24       # your home network, or use READER_HOST
    volumes:
      - ./opds_server.py:/app/opds_server.py:ro
      - ./shelfmark/books:/books:ro
      - ./opds-state:/state             # remembers which books were sent
```

The state folder must be writable by the service's `user`:

```bash
mkdir -p opds-state
```

```bash
docker compose up -d opds
```

Then, on the reader, open **File Transfer** and leave the screen on. The log shows what
happens:

```bash
docker compose logs -f opds
```

```
automatic push enabled, to /Pushed Books on the reader (scanning 192.168.1.0/24)
reader found at 192.168.1.50 (stock firmware)
sending: Author - Title.epub (512 KB)
  ok: verified on the reader
```

| Variable | Default | Purpose |
|---|---|---|
| `PUSH` | `0` | `1` enables the automatic push |
| `SCAN_SUBNET` | unset | Network to scan for the reader, for example `192.168.1.0/24` |
| `READER_HOST` | unset | Fixed IP address of the reader; faster than scanning |
| `DEST_DIR` | `/Pushed Books` | Folder on the reader's SD card |
| `STATE_FILE` | `/state/state.json` | Where the list of sent books is kept |
| `SETTLE_SECONDS` | `30` | A file must be this old before it is sent, so a download in progress is left alone |
| `POLL_SECONDS` | `15` | Pause between two checks |
| `SCAN_INTERVAL` | `45` | Minimum time between two network scans |

Good to know:

- Set either `SCAN_SUBNET` or `READER_HOST`: the stock firmware does not announce itself. The
  reader's last known address is tried first, so a scan is only needed when it changes.
- On first start, **every book in the folder** counts as new and is sent, unless a file
  with the same name is already in the destination folder.
- Deleting `opds-state/state.json` makes the service send everything again; books already in
  the destination folder are skipped.
- The push only works on your home network: the server must be able to reach the reader
  directly. The catalog, in contrast, also works through a reverse proxy.
- The reader and the server must be on the same network, with no Wi-Fi client isolation
  between them.

## Exposing it outside your home network

Without a password, anyone who can reach the port can download your books. Before publishing
the catalog on the internet:

- set `OPDS_USER` and `OPDS_PASSWORD`, **and**
- serve it over HTTPS through a reverse proxy, because basic auth sends the password in clear
  over plain HTTP.

Behind a reverse proxy, drop the `ports:` section so the catalog is only reachable through the
proxy. With Traefik labels, for example:

```yaml
  opds:
    # ... as above, without "ports:"
    labels:
      - traefik.enable=true
      - traefik.http.routers.opds.rule=Host(`opds.example.org`)
      - traefik.http.routers.opds.entrypoints=websecure
      - traefik.http.routers.opds.tls.certresolver=letsencrypt
      - traefik.http.services.opds.loadbalancer.server.port=8085
```

The reader's catalog URL then becomes `https://opds.example.org/opds`.

## Troubleshooting

- **The feed is empty**: the volume does not point at the folder Shelfmark writes to. Compare
  with `docker compose exec opds ls /books`.
- **Permission denied in the log**: set `user:` to the owner of the books folder.
- **The reader cannot connect**: it must be on the same network as the server (2.4 GHz Wi-Fi),
  and the port must be open on the host's firewall.
- **The push never finds the reader**: check that the firmware has a local file transfer
  screen at all (see the note above). The reader must be on that screen, on the
  same network as the server, and `SCAN_SUBNET` must cover its address. Giving the reader a
  fixed address in your router and setting `READER_HOST` is the most reliable setup.
- **`Permission denied` on `state.json`**: the `/state` folder is not writable by `user:`.
- **A title looks wrong**: the EPUB's own metadata is what gets shown; fix it in the file.
