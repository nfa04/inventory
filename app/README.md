# Home Inventory app (Flutter)

AGPL-3.0-or-later. See `../docs/CONTRACT.md` for the API/sync contract.

## Web assets (drift wasm)
`web/sqlite3.wasm` and `web/drift_worker.js` are required for the web build:
- `drift_worker.js`: copy from the pub cache, `~/.pub-cache/hosted/pub.dev/drift-<version>/drift_worker.js`
  (matching the drift version in `pubspec.lock`).
- `sqlite3.wasm`: download from the `sqlite3.dart` GitHub release matching the `sqlite3`
  version in `pubspec.lock`, e.g.
  `https://github.com/simolus3/sqlite3.dart/releases/download/sqlite3-3.9.2/sqlite3.wasm`.

## Commands
- `dart run build_runner build --delete-conflicting-outputs` (regenerate drift code)
- `flutter analyze && flutter test`
- `dart run tool/check_licenses.dart` (dependency license gate)
