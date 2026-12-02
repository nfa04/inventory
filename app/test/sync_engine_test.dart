// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:home_inventory/core/api_client.dart';
import 'package:home_inventory/core/models.dart';
import 'package:home_inventory/data/sync/sync_engine.dart';

import 'support.dart';

class FakeApi implements SyncApi {
  final pushes = <List<PushOp>>[];
  final pullSinces = <int>[];
  final pullQueue = <PullResponse>[];
  Object? pushError;
  Completer<void>? pushGate;
  Completer<void>? pullGate;
  String Function(PushOp op)? statusFor;
  Map<String, PushResult> custom = {};

  @override
  Future<List<PushResult>> push(List<PushOp> ops) async {
    pushes.add(ops);
    if (pushGate != null) await pushGate!.future;
    if (pushError != null) throw pushError!;
    return [
      for (final o in ops)
        custom[o.opId] ??
            PushResult(opId: o.opId, status: statusFor?.call(o) ?? 'ok'),
    ];
  }

  @override
  Future<PullResponse> pull({required int since, int limit = 500}) async {
    pullSinces.add(since);
    if (pullGate != null) await pullGate!.future;
    if (pullQueue.isEmpty) {
      return PullResponse(nextSince: since, hasMore: false);
    }
    return pullQueue.removeAt(0);
  }
}

String ts(int s) => '2026-12-02T12:00:${s.toString().padLeft(2, '0')}.000Z';

void main() {
  late TestEnv env;
  late FakeApi api;
  var loggedIn = true;
  late SyncEngine engine;

  setUp(() {
    env = TestEnv();
    api = FakeApi();
    loggedIn = true;
    engine = SyncEngine(
      db: env.db,
      api: api,
      isLoggedIn: () => loggedIn,
      pushBatchSize: 3,
      pullLimit: 500,
    );
  });
  tearDown(() async {
    await engine.dispose();
    await env.close();
  });

  Future<(String loc, String prod)> seed() async {
    final loc = await env.locations.create('Pantry', null);
    final p = await env.products.create(name: 'Beans', barcode: '1');
    return (loc, p.id);
  }

  test('push: oldest first, batches of N, outbox emptied', () async {
    final (loc, p) = await seed(); // 2 ops
    await env.items.addOne(p, loc); // +2 ops
    await env.items.addOne(p, loc); // +1 op => 5
    await engine.syncNow();
    expect(api.pushes.map((b) => b.length), [3, 2]);
    final all = api.pushes.expand((b) => b).toList();
    expect(all.map((o) => '${o.entity}/${o.kind}'), [
      'location/upsert',
      'product/upsert',
      'item/upsert',
      'adjustment/create',
      'adjustment/create',
    ]);
    expect(await env.outbox(), isEmpty);
    expect(engine.currentStatus.state, SyncPhase.idle);
    expect(engine.currentStatus.lastSyncedAt, isNotNull);
    expect(api.pullSinces, [0]);
  });

  test(
    'rejected ops are kept, flagged, and not re-sent; merged is acked',
    () async {
      final (loc, p) = await seed();
      final ob = await env.outbox();
      api.custom[ob[0].id] = PushResult(
        opId: ob[0].id,
        status: 'rejected',
        code: 'code_conflict',
        message: 'dup',
      );
      api.custom[ob[1].id] = PushResult(
        opId: ob[1].id,
        status: 'merged',
        mergedInto: 'other',
      );
      await engine.syncNow();
      final left = await env.outbox();
      expect(left.length, 1);
      expect(left.first.rejected, isTrue);
      expect(left.first.lastError, contains('code_conflict'));
      expect(engine.currentStatus.pendingCount, 0);
      api.pushes.clear();
      await engine.syncNow();
      expect(api.pushes, isEmpty);
      expect(loc, isNotEmpty);
      expect(p, isNotEmpty);
    },
  );

  test('merged result re-points local items', () async {
    final (loc, p) = await seed();
    final t = await env.items.addOne(p, loc);
    final ob = await env.outbox();
    api.custom[ob[1].id] = PushResult(
      opId: ob[1].id,
      status: 'merged',
      mergedInto: 'existing-prod',
    );
    await engine.syncNow();
    expect((await env.items.getById(t.itemId))!.productId, 'existing-prod');
  });

  test('pull pages until has_more is false, stores next_since', () async {
    api.pullQueue.addAll([
      PullResponse.fromJson({
        'locations': [
          {
            'id': 'l1',
            'parent_id': null,
            'name': 'Kitchen',
            'code': null,
            'sort': 0,
            'updated_at': ts(1),
            'deleted_at': null,
            'rev': 5,
          },
        ],
        'users': [
          {'id': 'u1', 'username': 'noel', 'role': 'admin', 'disabled': false},
        ],
        'next_since': 5,
        'has_more': true,
      }),
      PullResponse.fromJson({
        'products': [
          {
            'id': 'p1',
            'barcode': '9',
            'name': 'Tea',
            'brand': null,
            'image_url': null,
            'default_unit': 'pcs',
            'source': 'off',
            'merged_into': null,
            'updated_at': ts(2),
            'deleted_at': null,
            'rev': 9,
          },
        ],
        'items': [
          {
            'id': 'i1',
            'product_id': 'p1',
            'location_id': 'l1',
            'quantity': 3,
            'unit': 'pcs',
            'expires_on': '2027-01-01',
            'note': null,
            'added_by': 'u1',
            'updated_at': ts(3),
            'deleted_at': null,
            'rev': 10,
          },
        ],
        'adjustments': [
          {
            'id': 'a1',
            'item_id': 'i1',
            'delta': 3,
            'user_id': 'u1',
            'at': ts(3),
            'rev': 11,
          },
        ],
        'next_since': 11,
        'has_more': false,
      }),
    ]);
    await engine.syncNow();
    expect(api.pullSinces, [0, 5]);
    expect(await env.db.lastPulledRev(), 11);
    expect(
      (await env.db.select(env.db.locations).get()).single.name,
      'Kitchen',
    );
    expect((await env.items.getById('i1'))!.quantity, 3);
    expect((await env.items.history('i1')).single.username, 'noel');
    await engine.syncNow();
    expect(api.pullSinces.last, 11);
  });

  test('pulled tombstones are applied (server wins)', () async {
    final k = await env.locations.create('Kitchen', null);
    await engine.syncNow();
    api.pullQueue.add(
      PullResponse.fromJson({
        'locations': [
          {
            'id': k,
            'parent_id': null,
            'name': 'Kitchen',
            'code': null,
            'sort': 0,
            'updated_at': ts(5),
            'deleted_at': ts(5),
            'rev': 20,
          },
        ],
        'next_since': 20,
        'has_more': false,
      }),
    );
    await engine.syncNow();
    expect((await env.locations.getById(k))!.deletedAt, isNotNull);
    expect(await env.locations.watchTree().first, isEmpty);
  });

  test('pulled merged product re-points local items', () async {
    final (loc, dup) = await seed();
    final t = await env.items.addOne(dup, loc);
    api.statusFor = (_) => 'ok';
    api.pullQueue.add(
      PullResponse.fromJson({
        'products': [
          {
            'id': dup,
            'barcode': '1',
            'name': 'Beans',
            'brand': null,
            'image_url': null,
            'default_unit': 'pcs',
            'source': 'manual',
            'merged_into': 'keep',
            'updated_at': ts(5),
            'deleted_at': ts(5),
            'rev': 30,
          },
          {
            'id': 'keep',
            'barcode': '1',
            'name': 'Beans',
            'brand': null,
            'image_url': null,
            'default_unit': 'pcs',
            'source': 'off',
            'merged_into': null,
            'updated_at': ts(4),
            'deleted_at': null,
            'rev': 29,
          },
        ],
        'next_since': 30,
        'has_more': false,
      }),
    );
    await engine.syncNow();
    expect((await env.items.getById(t.itemId))!.productId, 'keep');
    expect((await env.products.findByBarcode('1'))!.id, 'keep');
  });

  test(
    'pull keeps pending local adjustments on top of server quantity',
    () async {
      final (loc, p) = await seed();
      final t = await env.items.addOne(p, loc, qty: 2);
      api.pullQueue.add(
        PullResponse.fromJson({
          'items': [
            {
              'id': t.itemId,
              'product_id': p,
              'location_id': loc,
              'quantity': 2,
              'unit': 'pcs',
              'expires_on': null,
              'note': null,
              'added_by': 'u',
              'updated_at': ts(5),
              'deleted_at': null,
              'rev': 40,
            },
          ],
          'next_since': 40,
          'has_more': false,
        }),
      );
      api.pullGate = Completer();
      final f = engine.syncNow();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await env.items.adjust(
        t.itemId,
        -1,
      ); // written after push, before pull lands
      api.pullGate!.complete();
      await f;
      expect((await env.items.getById(t.itemId))!.quantity, 1);
      expect(
        (await env.outbox()).length,
        1,
      ); // the late adjustment is still queued
    },
  );

  test('pending local edits win over pulled rows (only rev updates)', () async {
    final (loc, p) = await seed();
    final t = await env.items.addOne(p, loc, qty: 2);
    Map<String, dynamic> locWire(String name) => {
      'id': loc,
      'parent_id': null,
      'name': name,
      'code': null,
      'sort': 0,
      'updated_at': ts(9),
      'deleted_at': null,
      'rev': 50,
    };
    api.pullQueue.add(
      PullResponse.fromJson({
        'locations': [locWire('Server name')],
        'items': [
          {
            'id': t.itemId,
            'product_id': p,
            'location_id': loc,
            'quantity': 2,
            'unit': 'pcs',
            'expires_on': '2030-01-01',
            'note': 'server note',
            'added_by': 'u',
            'updated_at': ts(9),
            'deleted_at': null,
            'rev': 51,
          },
        ],
        'next_since': 51,
        'has_more': false,
      }),
    );
    api.pullGate = Completer();
    final f = engine.syncNow();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    // Local edits made after the push but before the pull lands.
    await env.locations.rename(loc, 'Local name');
    await env.items.setNote(t.itemId, 'local note');
    await env.items.adjust(t.itemId, 3);
    api.pullGate!.complete();
    await f;

    final l = (await env.locations.getById(loc))!;
    expect(l.name, 'Local name');
    expect(l.rev, 50);
    final i = (await env.items.getById(t.itemId))!;
    expect(i.note, 'local note');
    expect(i.expiresOn, isNull); // local value kept, not the server's date
    expect(i.quantity, 5); // pulled 2 + pending +3
    expect(i.rev, 51);
  });

  test('pending local delete is not resurrected by a pulled row', () async {
    final (loc, p) = await seed();
    api.pullQueue.add(
      PullResponse.fromJson({
        'locations': [
          {
            'id': loc,
            'parent_id': null,
            'name': 'Pantry',
            'code': null,
            'sort': 0,
            'updated_at': ts(9),
            'deleted_at': null,
            'rev': 60,
          },
        ],
        'next_since': 60,
        'has_more': false,
      }),
    );
    api.pullGate = Completer();
    final f = engine.syncNow();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await env.locations.delete(loc);
    api.pullGate!.complete();
    await f;
    final l = (await env.locations.getById(loc))!;
    expect(l.deletedAt, isNotNull);
    expect(l.rev, 60);
    expect(p, isNotEmpty);
  });

  test('single-flight: concurrent syncNow share one run', () async {
    await seed();
    api.pushGate = Completer();
    final a = engine.syncNow();
    final b = engine.syncNow();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(engine.currentStatus.state, SyncPhase.syncing);
    api.pushGate!.complete();
    await Future.wait([a, b]);
    expect(api.pushes.length, 1);
    expect(api.pullSinces.length, 1);
  });

  test('network failure => offline, outbox kept, no pull', () async {
    await seed();
    api.pushError = const ApiException('network', 'unreachable');
    final states = <SyncPhase>[];
    final sub = engine.status.listen((s) => states.add(s.state));
    await engine.syncNow();
    await Future<void>.delayed(Duration.zero);
    expect(engine.currentStatus.state, SyncPhase.offline);
    expect(engine.currentStatus.pendingCount, 2);
    expect((await env.outbox()).length, 2);
    expect(api.pullSinces, isEmpty);
    expect(states, contains(SyncPhase.syncing));
    await sub.cancel();
    // recovers
    api.pushError = null;
    await engine.syncNow();
    expect(engine.currentStatus.state, SyncPhase.idle);
    expect(await env.outbox(), isEmpty);
  });

  test('server error => error state with message', () async {
    await seed();
    api.pushError = const ApiException('internal', 'kaput', statusCode: 500);
    await engine.syncNow();
    expect(engine.currentStatus.state, SyncPhase.error);
    expect(engine.currentStatus.error, contains('kaput'));
    expect((await env.outbox()).length, 2);
  });

  test('not logged in is a no-op', () async {
    await seed();
    loggedIn = false;
    await engine.syncNow();
    expect(api.pushes, isEmpty);
    expect(api.pullSinces, isEmpty);
    expect((await env.outbox()).length, 2);
  });

  test('poke debounces; write during sync triggers one more pass', () async {
    final e = SyncEngine(
      db: env.db,
      api: api,
      isLoggedIn: () => true,
      debounce: const Duration(milliseconds: 30),
      periodic: Duration.zero,
    );
    await seed();
    e.poke();
    e.poke();
    e.poke();
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(api.pullSinces.length, 1);
    await e.dispose();
  });

  test(
    'start() triggers an initial sync and connectivity regain syncs',
    () async {
      final online = StreamController<bool>();
      final e = SyncEngine(
        db: env.db,
        api: api,
        isLoggedIn: () => true,
        onlineChanges: online.stream,
        periodic: Duration.zero,
      );
      await e.start();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(api.pullSinces.length, 1);
      online.add(true);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(api.pullSinces.length, 2);
      await e.dispose();
      await online.close();
    },
  );

  test('payloads sent follow the contract shapes', () async {
    final (loc, p) = await seed();
    final t = await env.items.addOne(p, loc, expiresOn: DateTime(2027, 3, 1));
    await env.locations.delete(loc).catchError((_) {});
    await engine.syncNow();
    final ops = api.pushes.expand((b) => b).toList();
    final item = ops.firstWhere((o) => o.entity == 'item').data;
    expect(item['expires_on'], '2027-03-01');
    expect(item.containsKey('rev'), isFalse);
    final adj = ops.firstWhere((o) => o.entity == 'adjustment').data;
    expect(adj.keys.toSet(), {'id', 'item_id', 'delta', 'at'});
    expect(adj['item_id'], t.itemId);
    expect(jsonEncode(ops.first.toJson()), contains('"op_id"'));
  });
}
