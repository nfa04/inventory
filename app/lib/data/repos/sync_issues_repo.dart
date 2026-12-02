// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:convert';

import 'package:drift/drift.dart';

import '../db/database.dart';

/// A rejected outbox entry shown in the "sync issues" list.
class SyncIssue {
  const SyncIssue(this.entry);
  final OutboxEntry entry;
  String get id => entry.id;
  String get entity => entry.entity;
  String get kind => entry.kind;
  String get error => entry.lastError ?? 'rejected';
  DateTime get createdAt => entry.createdAt;
  Map<String, dynamic> get payload =>
      jsonDecode(entry.payload) as Map<String, dynamic>;
}

class SyncIssuesRepo {
  SyncIssuesRepo(this._db);
  final AppDatabase _db;

  Stream<List<SyncIssue>> watchIssues() =>
      (_db.select(_db.outbox)
            ..where((o) => o.rejected.equals(true))
            ..orderBy([(o) => OrderingTerm.asc(o.createdAt)]))
          .watch()
          .map((l) => l.map(SyncIssue.new).toList());

  Future<List<SyncIssue>> issues() async => (await (_db.select(
    _db.outbox,
  )..where((o) => o.rejected.equals(true))).get()).map(SyncIssue.new).toList();

  /// Drops one rejected entry.
  Future<void> discard(String id) => (_db.delete(
    _db.outbox,
  )..where((o) => o.id.equals(id) & o.rejected.equals(true))).go();

  Future<void> discardAll() =>
      (_db.delete(_db.outbox)..where((o) => o.rejected.equals(true))).go();
}
