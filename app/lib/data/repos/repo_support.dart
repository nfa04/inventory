// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:convert';

import '../../core/ids.dart';
import '../db/database.dart';

/// Thrown by repositories when an operation is refused (the UI shows
/// [message]). [code] is a stable machine-readable reason.
class RepoException implements Exception {
  const RepoException(this.code, this.message);
  final String code;
  final String message;
  @override
  String toString() => 'RepoException($code): $message';
}

/// Shared plumbing for repositories: DB handle, clock, current user, the
/// sync poke and the outbox writer.
class RepoContext {
  RepoContext({
    required this.db,
    DateTime Function()? now,
    String? Function()? currentUserId,
    void Function()? pokeSync,
  }) : _now = now ?? DateTime.now,
       _currentUserId = currentUserId ?? (() => null),
       _poke = pokeSync ?? (() {});

  final AppDatabase db;
  final DateTime Function() _now;
  final String? Function() _currentUserId;
  final void Function() _poke;

  /// Current time as UTC truncated to milliseconds (the wire precision).
  DateTime now() {
    final t = _now();
    return DateTime.fromMillisecondsSinceEpoch(
      t.millisecondsSinceEpoch,
      isUtc: true,
    );
  }

  String? get currentUserId => _currentUserId();

  /// Runs [body] in ONE transaction (row changes + outbox entries), then
  /// pokes the (debounced) sync engine.
  Future<T> write<T>(Future<T> Function() body) async {
    final r = await db.transaction(body);
    _poke();
    return r;
  }

  /// Adds an outbox entry. Must be called inside [write].
  Future<void> enqueue(
    String entity,
    String kind,
    String entityId,
    Map<String, dynamic> payload,
  ) => db
      .into(db.outbox)
      .insert(
        OutboxCompanion.insert(
          id: newId(),
          entity: entity,
          kind: kind,
          entityId: entityId,
          payload: jsonEncode(payload),
          createdAt: now(),
        ),
      );
}
