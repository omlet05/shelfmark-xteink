# Self-hosted OPDS catalog with Docker Compose

The app fetches books of up to 8 MB. For bigger files, or simply to browse everything
Shelfmark has downloaded, the reader's built-in **OPDS catalog** client is the better tool.
Shelfmark does not ship an OPDS feed, so this repository includes a small one:
[`opds/opds_server.py`](../opds/opds_server.py), a single Python file with no dependencies
that lists a folder of ebooks, newest first.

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
- **A title looks wrong**: the EPUB's own metadata is what gets shown; fix it in the file.
