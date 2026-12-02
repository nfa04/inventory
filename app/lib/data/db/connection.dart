// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

/// Opens the on-device database: SQLite (FFI) on Android/iOS, drift's wasm
/// setup on the web. The web assets `sqlite3.wasm` and `drift_worker.js` must
/// be present in `web/` (see README.md).
QueryExecutor openAppConnection() {
  return driftDatabase(
    name: 'home_inventory',
    web: DriftWebOptions(
      sqlite3Wasm: Uri.parse('sqlite3.wasm'),
      driftWorker: Uri.parse('drift_worker.js'),
    ),
  );
}
