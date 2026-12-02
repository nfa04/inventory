// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';

import '../../core/api_client.dart';
import '../../core/models.dart';
import '../../core/wire.dart';
import '../db/database.dart';
import '../wire_mapping.dart';

enum SyncPhase { idle, syncing, offline, error }

class SyncStatus {
  const SyncStatus({
    this.state = SyncPhase.idle,
    this.lastSyncedAt,
    this.pendingCount = 0,
    this.error,
  });
  final SyncPhase state;
  final DateTime? lastSyncedAt;

  /// Outbox entries not yet acknowledged (rejected ones excluded).
  final int pendingCount;
  final String? error;

  SyncStatus copyWith({
    SyncPhase? state,
    DateTime? lastSyncedAt,
    int? pendingCount,
    String? error,
    bool clearError = false,
  }) => SyncStatus(
    state: state ?? this.state,
    lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
    pendingCount: pendingCount ?? this.pendingCount,
    error: clearError ? null : (error ?? this.error),
  );

  @override
  String toString() =>
      'SyncStatus($state, pending=$pendingCount, last=$lastSyncedAt, err=$error)';
}

/// Implements the client sync algorithm of docs/CONTRACT.md:
/// push the outbox (oldest first, batches <= 200), then pull until
/// `has_more` is false. Single-flight; not logged in => no-op.
class SyncEngine {
  SyncEngine({
    required this.db,
    required this.api,
    required this.isLoggedIn,
    this.onlineChanges,
    this.debounce = const Duration(seconds: 2),
    this.periodic = const Duration(seconds: 60),
    this.pushBatchSize = 200,
    this.pullLimit = 500,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final AppDatabase db;
  final SyncApi api;
  final bool Function() isLoggedIn;
  final Duration debounce;
  final Duration periodic;
  final int pushBatchSize;
  final int pullLimit;
  final Stream<bool>? onlineChanges;
  final DateTime Function() _now;

  final _controller = StreamController<SyncStatus>.broadcast();
  SyncStatus _status = const SyncStatus();
  Timer? _debounceTimer;
  Timer? _periodicTimer;
  StreamSubscription<bool>? _onlineSub;
  StreamSubscription<int>? _pendingSub;
  Future<void>? _inFlight;
  bool _rerun = false;
  bool _started = false;
  bool _disposed = false;

  SyncStatus get currentStatus => _status;

  /// Emits the current status first, then every change.
  Stream<SyncStatus> get status async* {
    yield _status;
    yield* _controller.stream;
  }

  void _emit(SyncStatus s) {
    _status = s;
    if (!_controller.isClosed) _controller.add(s);
  }

  /// Starts the triggers: an initial sync, connectivity regained, periodic.
  Future<void> start() async {
    if (_started || _disposed) return;
    _started = true;
    final lastStr = await db.getState(AppDatabase.lastSyncedAtKey);
    if (lastStr != null) {
      _emit(_status.copyWith(lastSyncedAt: DateTime.tryParse(lastStr)));
    }
    _pendingSub = _pendingCountStream().listen((n) {
      _emit(_status.copyWith(pendingCount: n));
    });
    _onlineSub = onlineChanges?.listen((online) {
      if (online) unawaited(syncNow());
    });
    if (periodic > Duration.zero) {
      _periodicTimer = Timer.periodic(periodic, (_) => unawaited(syncNow()));
    }
    unawaited(syncNow());
  }

  Stream<int> _pendingCountStream() {
    final count = db.outbox.id.count();
    final q = db.selectOnly(db.outbox)
      ..addColumns([count])
      ..where(db.outbox.rejected.equals(false));
    return q.map((r) => r.read(count) ?? 0).watchSingle();
  }

  /// Called after local writes: runs a sync [debounce] after the last call
  /// (and once more after a running sync, if one is in progress).
  void poke() {
    if (_disposed || !isLoggedIn()) return;
    if (_inFlight != null) _rerun = true;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(debounce, () => unawaited(syncNow()));
  }

  /// Runs a sync now. If one is already running, returns that run's future
  /// (single-flight).
  Future<void> syncNow() {
    if (_disposed) return Future.value();
    final running = _inFlight;
    if (running != null) return running;
    final f = _runLoop();
    _inFlight = f;
    return f.whenComplete(() => _inFlight = null);
  }

  Future<void> _runLoop() async {
    do {
      _rerun = false;
      await _syncOnce();
      // A write that landed during the sync gets its own pass (only after a
      // clean pass, so failures don't spin).
    } while (_rerun && _status.state == SyncPhase.idle && !_disposed);
  }

  Future<void> _syncOnce() async {
    if (!isLoggedIn()) {
      _emit(_status.copyWith(state: SyncPhase.idle, clearError: true));
      return;
    }
    _emit(_status.copyWith(state: SyncPhase.syncing, clearError: true));
    try {
      await _push();
      await _pull();
      final t = _now();
      await db.setState(AppDatabase.lastSyncedAtKey, fmtTs(t));
      _emit(
        _status.copyWith(
          state: SyncPhase.idle,
          lastSyncedAt: t,
          pendingCount: await _pendingCount(),
          clearError: true,
        ),
      );
    } on ApiException catch (e) {
      _emit(
        _status.copyWith(
          state: e.isNetwork ? SyncPhase.offline : SyncPhase.error,
          error: e.isNetwork ? null : '${e.code}: ${e.message}',
          clearError: e.isNetwork,
          pendingCount: await _pendingCount(),
        ),
      );
    } catch (e) {
      _emit(
        _status.copyWith(
          state: SyncPhase.error,
          error: e.toString(),
          pendingCount: await _pendingCount(),
        ),
      );
    }
  }

  Future<int> _pendingCount() async {
    final count = db.outbox.id.count();
    final r =
        await (db.selectOnly(db.outbox)
              ..addColumns([count])
              ..where(db.outbox.rejected.equals(false)))
            .getSingle();
    return r.read(count) ?? 0;
  }

  // ---------------------------------------------------------------- push

  Future<void> _push() async {
    while (true) {
      final batch =
          await (db.select(db.outbox)
                ..where((o) => o.rejected.equals(false))
                ..orderBy([
                  (o) => OrderingTerm.asc(const CustomExpression<int>('rowid')),
                ])
                ..limit(pushBatchSize))
              .get();
      if (batch.isEmpty) return;
      final ops = [
        for (final o in batch)
          PushOp(
            opId: o.id,
            entity: o.entity,
            kind: o.kind,
            data: jsonDecode(o.payload) as Map<String, dynamic>,
          ),
      ];
      final results = await api.push(ops);
      final byId = {for (final r in results) r.opId: r};
      var handled = 0;
      await db.transaction(() async {
        for (final o in batch) {
          final r = byId[o.id];
          if (r == null) continue;
          switch (r.status) {
            case 'ok':
            case 'merged':
              await (db.delete(
                db.outbox,
              )..where((t) => t.id.equals(o.id))).go();
              handled++;
              if (r.status == 'merged' && r.mergedInto != null) {
                await _repointProduct(o.entityId, r.mergedInto!);
              }
            case 'rejected':
              await (db.update(
                db.outbox,
              )..where((t) => t.id.equals(o.id))).write(
                OutboxCompanion(
                  rejected: const Value(true),
                  lastError: Value(
                    '${r.code ?? 'rejected'}: ${r.message ?? ''}'.trim(),
                  ),
                ),
              );
              handled++;
            default:
              break; // unknown status: leave queued
          }
        }
      });
      if (handled == 0) {
        throw const ApiException(
          'internal',
          'Server returned no usable push results',
        );
      }
    }
  }

  /// Local items of [fromId] now belong to [toId] (server did the same).
  Future<void> _repointProduct(String fromId, String toId) async {
    if (fromId == toId) return;
    await (db.update(db.items)..where((i) => i.productId.equals(fromId))).write(
      ItemsCompanion(productId: Value(toId)),
    );
  }

  // ---------------------------------------------------------------- pull

  Future<void> _pull() async {
    var since = await db.lastPulledRev();
    while (true) {
      final page = await api.pull(since: since, limit: pullLimit);
      await _applyPage(page);
      if (page.nextSince > since) {
        since = page.nextSince;
        await db.setState(AppDatabase.lastPulledRevKey, since.toString());
      } else if (page.hasMore) {
        return; // no progress; avoid spinning
      }
      if (!page.hasMore) return;
    }
  }

  Future<void> _applyPage(PullResponse p) async {
    await db.transaction(() async {
      // Unpushed local adjustments are not in the pulled quantity yet (e.g.
      // written while this sync ran); keep them applied on top.
      final pending = <String, double>{};
      if (p.items.isNotEmpty) {
        final adjOps =
            await (db.select(db.outbox)..where(
                  (o) =>
                      o.entity.equals('adjustment') & o.rejected.equals(false),
                ))
                .get();
        for (final o in adjOps) {
          final d = jsonDecode(o.payload) as Map<String, dynamic>;
          final id = d['item_id'] as String;
          pending[id] = (pending[id] ?? 0) + (d['delta'] as num).toDouble();
        }
      }

      // Pending local edits win over pulled rows (docs/CONTRACT.md): for ids
      // with an un-pushed upsert/delete, keep the local fields and only take
      // the new `rev` (items: quantity = pulled + pending adjustments).
      final dirty = <String, Set<String>>{};
      final edits =
          await (db.select(db.outbox)..where(
                (o) =>
                    o.entity.isIn(['location', 'product', 'item']) &
                    o.kind.isIn(['upsert', 'delete']) &
                    o.rejected.equals(false),
              ))
              .get();
      for (final o in edits) {
        (dirty[o.entity] ??= {}).add(o.entityId);
      }
      bool keep(String entity, Map<String, dynamic> j) =>
          dirty[entity]?.contains(j['id']) ?? false;

      Future<void> keepLocal(
        TableInfo<Table, dynamic> table,
        String id,
        int rev, {
        double? quantity,
      }) async {
        final sets = quantity == null ? 'rev = ?' : 'rev = ?, quantity = ?';
        await db.customUpdate(
          'UPDATE ${table.actualTableName} SET $sets WHERE id = ?',
          variables: [
            Variable.withInt(rev),
            if (quantity != null) Variable.withReal(quantity),
            Variable.withString(id),
          ],
          updates: {table},
          updateKind: UpdateKind.update,
        );
      }

      int revOf(Map<String, dynamic> j) => (j['rev'] as num?)?.toInt() ?? 0;

      final locIns = <LocationsCompanion>[];
      for (final j in p.locations) {
        if (keep('location', j)) {
          await keepLocal(db.locations, j['id'] as String, revOf(j));
        } else {
          locIns.add(locationFromWire(j));
        }
      }
      final prodIns = <ProductsCompanion>[];
      for (final j in p.products) {
        if (keep('product', j)) {
          await keepLocal(db.products, j['id'] as String, revOf(j));
        } else {
          prodIns.add(productFromWire(j));
        }
      }
      final itemIns = <ItemsCompanion>[];
      for (final j in p.items) {
        final add = pending[j['id']] ?? 0;
        if (keep('item', j)) {
          final q = ((j['quantity'] as num?) ?? 0).toDouble() + add;
          await keepLocal(db.items, j['id'] as String, revOf(j), quantity: q);
        } else {
          itemIns.add(itemFromWire(j, quantityAdd: add));
        }
      }

      await db.batch((b) {
        b.insertAllOnConflictUpdate(db.locations, locIns);
        b.insertAllOnConflictUpdate(db.products, prodIns);
        b.insertAllOnConflictUpdate(db.items, itemIns);
        b.insertAllOnConflictUpdate(
          db.adjustments,
          p.adjustments.map(adjustmentFromWire).toList(),
        );
      });

      // Merged products: re-point local items to the target.
      for (final j in p.products) {
        final into = j['merged_into'] as String?;
        if (into != null) await _repointProduct(j['id'] as String, into);
      }

      // Users: always the full list.
      if (p.users.isNotEmpty) {
        await db.delete(db.users).go();
        await db.batch((b) {
          b.insertAll(db.users, p.users.map(userFromWire).toList());
        });
      }
    });
  }

  Future<void> dispose() async {
    _disposed = true;
    _debounceTimer?.cancel();
    _periodicTimer?.cancel();
    await _onlineSub?.cancel();
    await _pendingSub?.cancel();
    await _controller.close();
  }
}
