# CI / release pipeline

Workflows live in `.github/workflows/`. Actions are pinned to major version tags; Dependabot (weekly) updates actions, cargo (`/server`) and pub (`/app`).

## Workflows

- `ci.yml` runs on push to master/main, pull requests and manual dispatch. Concurrent runs for the same ref are cancelled. A `changes` job filters by path (`server/**`, `app/**`; editing a workflow or `docs/CONTRACT.md` runs everything; manual runs run everything).
  - `server`: Postgres 17 service, `cargo fmt --check`, `cargo clippy --all-targets -- -D warnings`, `cargo test`, `cargo check` of `server/loadtest` if present.
  - `e2e`: runs `scripts/e2e.sh` (Postgres service, Rust and Flutter): a fresh database, the real server, and `flutter test --tags e2e` with two simulated devices syncing through the real `SyncEngine` (`app/test/e2e/`). Runs when `server/` or `app/` changes; `build` waits for it.
  - `server-licenses`: `cargo deny check licenses bans` (uses `server/deny.toml`).
  - `app-checks`: pub get, drift codegen, `dart format --set-exit-if-changed lib test tool`, `flutter analyze`, `flutter test`, `tool/check_licenses.dart`.
  - `build`: calls `build.yml` once the relevant checks pass.
- `ci.yml` also has a build-only `docker` job (no push) that runs when `Dockerfile`, `.dockerignore` or `deploy/**` change; it also validates the compose file.
- `build.yml` (reusable) builds: server release binary, Android (split APKs + AAB), web (wasm), Linux, Windows, macOS, iOS. Artifacts are kept 14 days.
- `release.yml` runs on `v*` tags: calls `build.yml`, then creates a GitHub Release with all artifacts attached. Only the `release` job has `contents: write`. The `docker` job (only `packages: write` there) builds the multi-arch (amd64/arm64) image and pushes it to `ghcr.io/<owner>/<repo>` with semver tags and `latest`.

Job graph: `changes` -> `server`, `server-licenses`, `app-checks`, `e2e` -> `build` (server-binary, android, web, linux, windows, macos, ios in parallel).

## Cutting a release

    git tag v0.1.0 && git push --tags

## Android signing

Set these repository secrets to get release-signed APK/AAB:
`ANDROID_KEYSTORE_BASE64` (`base64 -w0 release.jks`), `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`.
CI writes `app/android/key.properties` (git-ignored) from them; `app/android/app/build.gradle.kts` uses it when present and otherwise falls back to the debug key. Without the secrets the APK/AAB are debug-signed and not suitable for the Play Store.
For a local signed build, create `app/android/key.properties` with `storeFile`, `storePassword`, `keyAlias`, `keyPassword`.

## Unsigned artifacts

- iOS `Runner.app` is built with `--no-codesign`: it cannot be installed as is.
- macOS `.app` is not signed or notarized (Gatekeeper will warn).
- Windows and Linux bundles are unsigned.
- Android is debug-signed unless the secrets above are set.

## Web

drift on the web needs `app/web/sqlite3.wasm` and `app/web/drift_worker.js`. They are committed; keep them in step with the `sqlite3`/`drift` versions in `app/pubspec.lock`. The build job fails if they are missing.
