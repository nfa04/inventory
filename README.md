<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# Home Inventory

A self-hosted food inventory for your household. Scan a shelf label, scan a product, and the app
knows what you have and where it is. It works offline on your phone and syncs to a small server you
run at home.

## Features

- Locations as a tree (pantry > shelf 2 > box), each with a printable QR/barcode label.
- Scan session: scan a location code once, then scan products to add, remove or move them.
  Quantities are kept as append-only adjustments, so two people editing at the same time never lose a change.
- Product lookup by barcode through [Open Food Facts](https://world.openfoodfacts.org) (optional), plus manual products.
- Expiry dates and an "Expiring soon" view.
- Offline-first: every client has a local SQLite (drift) database and an outbox; sync is push then pull.
- Several users per household (admin and member roles), managed from the web dashboard.
- One codebase for Android, iOS, web, Linux, macOS and Windows. The server also serves the web app,
  which doubles as the admin dashboard.
- No Google services (no Play Services, ML Kit or Firebase).

## Architecture

```
  Phone / tablet / desktop app (Flutter)          Browser (same Flutter app, wasm)
   local SQLite (drift) + outbox                   local SQLite in the browser
              \                                      /
               \----------- HTTPS (JSON) ------------/
                                 |
                       Reverse proxy (Caddy / Traefik)   <- TLS, required for web camera
                                 |
                  +--------------+--------------+
                  |  server (Rust, Axum, ~12 MiB)|  serves /api/* and the web app at /
                  +--------------+--------------+
                                 | sqlx
                          PostgreSQL 17 (db)  ---> optional nightly pg_dump (backup)
                                 |
              server --HTTPS--> Open Food Facts (barcode lookups, optional)
```

The API and sync rules are defined in [docs/CONTRACT.md](docs/CONTRACT.md). CI is described in
[.github/README-ci.md](.github/README-ci.md).

## Quick start (Docker or Podman)

You need Docker Compose v2 (or `podman compose`) and a way to terminate HTTPS.

```sh
git clone <this repo> inventory && cd inventory
cp deploy/.env.example deploy/.env
$EDITOR deploy/.env          # set POSTGRES_PASSWORD, ADMIN_BOOTSTRAP_PASSWORD, SOURCE_URL
docker compose -f deploy/docker-compose.yml up -d
```

Generate secrets with `openssl rand -hex 24`. The first start builds the image locally (the Flutter
and Rust builds take several minutes). To skip the build, set `INVENTORY_IMAGE=ghcr.io/<owner>/<repo>:latest`
in `deploy/.env` and run `docker compose -f deploy/docker-compose.yml pull` first.

The server listens on `127.0.0.1:8080` only (change `HOST_BIND`/`HOST_PORT` in `.env`). Check it:

```sh
curl http://127.0.0.1:8080/healthz      # ok
curl http://127.0.0.1:8080/api/about
```

### Reverse proxy and HTTPS

Browsers only allow camera access on HTTPS, so the web scanner needs TLS. Phones also should not send
tokens over plain HTTP.

Caddy (automatic certificates): see [deploy/Caddyfile.example](deploy/Caddyfile.example). In short:

```
inventory.example.com {
	reverse_proxy 127.0.0.1:8080
}
```

Traefik: add labels to the `server` service (and attach it to Traefik's network):

```yaml
    labels:
      - traefik.enable=true
      - traefik.http.routers.inventory.rule=Host(`inventory.example.com`)
      - traefik.http.routers.inventory.entrypoints=websecure
      - traefik.http.routers.inventory.tls.certresolver=letsencrypt
      - traefik.http.services.inventory.loadbalancer.server.port=8080
```

### First login

Open `https://inventory.example.com/`, log in with `ADMIN_BOOTSTRAP_USER` / `ADMIN_BOOTSTRAP_PASSWORD`
from your `.env`, then create accounts for the rest of the household under Settings (gear button).

## Installing the app on a phone

- **Releases / CI artifacts:** tagged releases attach Android APKs (split per ABI) and an AAB, web, Linux,
  Windows and macOS builds. Every CI run also uploads them as workflow artifacts (kept 14 days).
  Android APKs are signed with the debug key unless the maintainer configured signing secrets; iOS builds are
  unsigned (`--no-codesign`) and need your own signing to install.
- **Build from source:**
  ```sh
  cd app
  flutter pub get
  dart run build_runner build --delete-conflicting-outputs
  flutter build apk --release --split-per-abi     # or: flutter run
  ```
- **F-Droid friendly:** the app uses no Google services or proprietary SDKs, so it can be packaged
  for F-Droid; no F-Droid listing exists yet.
- **Web:** just open your server URL; on a phone you can "Add to home screen".

In the app, enter your server URL (`https://inventory.example.com`) and log in.

## First steps

1. **Create locations** (Locations tab): rooms, shelves, boxes. Nest them as deep as you like. Tap a location
   to see what is in it, scan or add items into it, and rename, move or label it from its menu.
2. **Print labels:** choose *Show or print label* in a location's menu, or the printer button for whole sheets
   (PDF). Stick them on the shelves. *Use an existing sticker* assigns a code you already have.
3. **Scan session:** open Scan, scan a location label (it stays selected), then scan products. Pick
   Add, Remove or Move. A product the server does not know is looked up on Open Food Facts, or you
   can add it by hand and set an expiry date. The card at the bottom shows the last scan, with its count and Undo.
4. **Without a barcode:** use *Add item* in the Inventory tab. Change quantities directly in the list; open an
   item to edit its name, brand, unit, expiry date or note.

Settings are behind the gear button.

## Configuration

All server settings are environment variables, documented in [deploy/.env.example](deploy/.env.example)
and at the bottom of [docs/CONTRACT.md](docs/CONTRACT.md): `DATABASE_URL`, `BIND`, `WEB_DIR`, `OFF_ENABLED`,
`OFF_BASE_URL`, `ADMIN_BOOTSTRAP_USER`, `ADMIN_BOOTSTRAP_PASSWORD`, `HOUSEHOLD_NAME`, `SOURCE_URL`, `RUST_LOG`.

## Backups and restore

Turn on the nightly backup sidecar (03:00 UTC, keeps the newest 14 dumps in `deploy/backups/`):

```sh
docker compose -f deploy/docker-compose.yml --profile backup up -d
```

Manual dump:

```sh
docker compose -f deploy/docker-compose.yml exec -T db \
  sh -c 'pg_dump -U "$POSTGRES_USER" --no-owner "$POSTGRES_DB"' | gzip > inventory-$(date +%F).sql.gz
```

Restore into a fresh database (stop the server first):

```sh
docker compose -f deploy/docker-compose.yml stop server
docker compose -f deploy/docker-compose.yml exec -T db \
  sh -c 'dropdb -U "$POSTGRES_USER" "$POSTGRES_DB" && createdb -U "$POSTGRES_USER" "$POSTGRES_DB"'
gunzip -c inventory-2026-12-02.sql.gz | docker compose -f deploy/docker-compose.yml exec -T db \
  sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB"'
docker compose -f deploy/docker-compose.yml start server
```

Keep backups off the machine too (rsync, restic, ...). The `db-data` volume alone is not a backup.

## Updating

```sh
git pull
docker compose -f deploy/docker-compose.yml up -d --build      # local build
# or, with INVENTORY_IMAGE pointing at GHCR:
docker compose -f deploy/docker-compose.yml pull && docker compose -f deploy/docker-compose.yml up -d
```

Database migrations run automatically on server start. Take a backup before upgrading across versions.
Installed apps keep working offline; update them from the new release.

## Resource usage

Measured with `server/loadtest` (see [server/loadtest/RESULTS.md](server/loadtest/RESULTS.md); noisy shared host,
about 63,000 seeded rows, 20 simulated devices):

- Server: about 12 MiB RSS idle, 36 MiB peak after a 20-login burst. The compose limit is 64 MiB.
- PostgreSQL: 133-178 MB with default settings. `deploy/postgres.conf` lowers `shared_buffers` to 32 MB
  and caps connections at 20; its memory saving is to be measured over time. The compose limit is 128 MiB.
- Cold sync of the full 63k-row dataset takes under 1 s on the server; steady-state sync of 20 devices is about 400-950 ops/s.

## Development

```sh
# Postgres for development (port 55432)
podman run -d --name inv-pg-dev -p 55432:5432 \
  -e POSTGRES_USER=inventory -e POSTGRES_PASSWORD=dev -e POSTGRES_DB=inventory postgres:17-alpine

# Server (migrations run on start; the web build is optional)
cd server
export DATABASE_URL=postgres://inventory:dev@localhost:55432/inventory
export ADMIN_BOOTSTRAP_USER=admin ADMIN_BOOTSTRAP_PASSWORD=devpassword
cargo run
# Tests need a superuser (sqlx::test creates temporary databases):
DATABASE_URL=postgres://postgres:postgres@localhost:5432/postgres cargo test

# App
cd ../app
flutter pub get
dart run build_runner build --delete-conflicting-outputs
flutter run -d chrome        # or a device; set the server URL in the app
flutter test

# End-to-end sync test (real server + two simulated devices; needs the dev Postgres above)
cd .. && scripts/e2e.sh
```

Flutter 3.47.7 is what CI uses. Web builds need `app/web/sqlite3.wasm` and `app/web/drift_worker.js`
(committed; their versions must match `pubspec.lock`). Build the container locally with
`podman build --format docker -t home-inventory .`.

## License

Home Inventory is licensed under the **GNU AGPL-3.0-or-later** (see [LICENSE](LICENSE)). Because the
server is accessed over a network, section 13 requires that users of a running instance can get its
source, including your modifications if you made any. Set `SOURCE_URL` to where that source is
published (this repository, or your fork). It is returned by `GET /api/about` and shown in the app under
Settings, About.

Third-party notices:

- Product data from [Open Food Facts](https://world.openfoodfacts.org) is (c) Open Food Facts contributors,
  available under the Open Database License (ODbL). The app shows this attribution on product details.
- The web scanner bundles [zxing-js](https://github.com/zxing-js/library) (Apache-2.0); its license is in
  `app/web/zxing-library.LICENSE.txt`.
- Label PDFs embed [DejaVu Sans](https://dejavu-fonts.github.io/) (Bitstream Vera license + public domain; license text in
  `app/assets/fonts/DejaVu-LICENSE.txt` and on the app's license page).
- Dependency licenses are restricted to an allow-list (MIT, BSD, Apache-2.0, ISC, Zlib, MPL-2.0, ...) and enforced
  in CI with `cargo-deny` and `app/tool/check_licenses.dart`. The app lists them under Open-source licenses.
