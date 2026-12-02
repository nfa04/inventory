// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:drift/drift.dart';

import 'tables.dart';

part 'database.g.dart';

@DriftDatabase(
  tables: [Locations, Products, Items, Adjustments, Users, Outbox, SyncState],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  @override
  int get schemaVersion => 1;

  static const lastPulledRevKey = 'last_pulled_rev';
  static const lastSyncedAtKey = 'last_synced_at';

  Future<String?> getState(String key) async {
    final row = await (select(
      syncState,
    )..where((t) => t.key.equals(key))).getSingleOrNull();
    return row?.value;
  }

  Future<void> setState(String key, String value) =>
      into(syncState)
          .insertOnConflictUpdate(SyncStateEntry(key: key, value: value));

  Future<int> lastPulledRev() async =>
      int.tryParse(await getState(lastPulledRevKey) ?? '') ?? 0;

  /// Wipes all local data (used on logout / server switch).
  Future<void> wipe() async {
    await transaction(() async {
      for (final t in allTables) {
        await delete(t).go();
      }
    });
  }
}
