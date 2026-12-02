// SPDX-License-Identifier: AGPL-3.0-or-later
@Tags(['e2e'])
library;

import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart'
    show BooleanExpressionOperators, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:home_inventory/core/api_client.dart';
import 'package:home_inventory/core/label_codes.dart';
import 'package:home_inventory/data/db/database.dart';
import 'package:home_inventory/data/repos/item_repo.dart';
import 'package:home_inventory/data/repos/location_repo.dart';
import 'package:home_inventory/data/repos/product_repo.dart';
import 'package:home_inventory/data/repos/repo_support.dart';
import 'package:home_inventory/data/repos/sync_issues_repo.dart';
import 'package:home_inventory/data/sync/sync_engine.dart';

// End-to-end: the real ApiClient, SyncEngine and repositories (in-memory
// drift DBs for two devices, A = admin, B = a member of the same household)
// against a real server. Run through scripts/e2e.sh, or by hand:
//   E2E_SERVER_URL=http://127.0.0.1:8080 flutter test --tags e2e
// The server needs ADMIN_BOOTSTRAP_USER/PASSWORD (E2E_ADMIN_USER /
// E2E_ADMIN_PASSWORD here, default admin / e2e-admin-password) and
// OFF_ENABLED=false.

final String? serverUrl = Platform.environment['E2E_SERVER_URL'];
final _rng = Random();

String _rand([int n = 6]) => List.generate(
  n,
  (_) => 'abcdefghjkmnpqrstvwxyz0123456789'[_rng.nextInt(32)],
).join();

/// A barcode no other test (or earlier run) used.
String _barcode() => List.generate(13, (_) => _rng.nextInt(10)).join();

/// One simulated phone: local DB, repositories and a real sync engine.
class Device {
  Device._(
    this.name,
    this.db,
    this.api,
    this.engine,
    this.locations,
    this.products,
    this.items,
    this.userId,
  );

  final String name;
  final AppDatabase db;
  final ApiClient api;
  final SyncEngine engine;
  final LocationRepo locations;
  final ProductRepo products;
  final ItemRepo items;
  final String userId;

  static Device create(String name, String token, String userId) {
    final db = AppDatabase(NativeDatabase.memory());
    final api = ApiClient(baseUrl: serverUrl!, tokenProvider: () => token);
    final ctx = RepoContext(db: db, currentUserId: () => userId);
    final engine = SyncEngine(
      db: db,
      api: api,
      isLoggedIn: () => true,
      // Syncs only happen when the test says so ("offline" in between).
      debounce: const Duration(hours: 1),
      periodic: Duration.zero,
    );
    return Device._(
      name,
      db,
      api,
      engine,
      LocationRepo(ctx),
      ProductRepo(ctx, api),
      ItemRepo(ctx),
      userId,
    );
  }

  Future<void> sync() async {
    await engine.syncNow();
    final s = engine.currentStatus;
    expect(s.state, SyncPhase.idle, reason: 'device $name sync failed: $s');
    expect(s.pendingCount, 0, reason: 'device $name has unsent ops: $s');
  }

  /// A comparable dump of all synced tables (including `rev`).
  Future<Map<String, List<String>>> dump() async {
    Future<List<String>> rows<T>(Future<List<T>> q) async =>
        (await q).map((e) => e.toString()).toList()..sort();
    return {
      'locations': await rows(db.select(db.locations).get()),
      'products': await rows(db.select(db.products).get()),
      'items': await rows(db.select(db.items).get()),
      'adjustments': await rows(db.select(db.adjustments).get()),
    };
  }

  Future<void> close() async {
    await engine.dispose();
    await db.close();
  }
}

void main() {
  late ApiClient admin;
  String? adminToken;
  late String adminId;
  late String memberToken;
  late String memberId;
  late String memberName;
  late String adminName;
  late Device a;
  late Device b;
  late String p; // unique naming prefix of the current test

  setUpAll(() async {
    if (serverUrl == null) return;
    // flutter_test replaces dart:io's HTTP client with one that fails every
    // request; these tests talk to a real server.
    HttpOverrides.global = null;
    // Two in-memory databases (devices A and B) on purpose.
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    adminName = Platform.environment['E2E_ADMIN_USER'] ?? 'admin';
    final adminPw =
        Platform.environment['E2E_ADMIN_PASSWORD'] ?? 'e2e-admin-password';
    admin = ApiClient(baseUrl: serverUrl!, tokenProvider: () => adminToken);
    final login = await admin.login(adminName, adminPw);
    adminToken = login.token;
    adminId = login.user.id;
    memberName = 'member-${_rand()}';
    await admin.createUser(
      username: memberName,
      password: 'member-password-1',
      role: 'member',
    );
    final m = await ApiClient(baseUrl: serverUrl!)
        .login(memberName, 'member-password-1');
    memberToken = m.token;
    memberId = m.user.id;
    expect(m.householdId, login.householdId);
  });

  setUp(() {
    if (serverUrl == null) return;
    p = 'E${_rand(4)}';
    a = Device.create('A', adminToken!, adminId);
    b = Device.create('B', memberToken, memberId);
  });

  tearDown(() async {
    if (serverUrl == null) return;
    await a.close();
    await b.close();
  });

  final skip = serverUrl == null ? 'E2E_SERVER_URL not set' : null;

  test(
    '1. location tree, products and items created offline on A reach B',
    () async {
      final kitchen = await a.locations.create('$p Kitchen', null);
      final shelf = await a.locations.create('$p Shelf', kitchen);
      final box = await a.locations.create('$p Box', shelf);
      final beans = await a.products.create(
        name: '$p Beans',
        barcode: _barcode(),
        brand: 'Brand',
      );
      final rice = await a.products.create(name: '$p Rice', defaultUnit: 'kg');
      await a.items.addOne(beans.id, shelf, qty: 3);
      await a.items.addOne(
        rice.id,
        box,
        qty: 0.5,
        expiresOn: DateTime.utc(2027, 3, 1),
        unit: 'kg',
      );

      await a.sync();
      await b.sync();
      await a.sync(); // A learns the final revs

      expect(await b.locations.pathOf(box), '$p Kitchen › $p Shelf › $p Box');
      expect(await a.locations.pathOf(box), await b.locations.pathOf(box));
      final dumpA = await a.dump();
      final dumpB = await b.dump();
      expect(dumpB, dumpA);

      final stock = await (b.db.select(
        b.db.items,
      )..where((i) => i.locationId.isIn([shelf, box]))).get();
      expect(stock.length, 2);
      final byProduct = {for (final i in stock) i.productId: i};
      expect(byProduct[beans.id]!.quantity, 3);
      expect(byProduct[rice.id]!.quantity, 0.5);
      expect(byProduct[rice.id]!.expiresOn, '2027-03-01');
      expect(byProduct[rice.id]!.unit, 'kg');
      expect((await b.products.findByBarcode(beans.barcode!))?.id, beans.id);
    },
    skip: skip,
  );

  test('2. concurrent +1 on the same item adds up on both', () async {
    final loc = await a.locations.create('$p Pantry', null);
    final prod = await a.products.create(name: '$p Pasta');
    await a.items.addOne(prod.id, loc, qty: 5);
    await a.sync();
    await b.sync();

    // Both offline: each adds one.
    await a.items.addOne(prod.id, loc);
    await b.items.addOne(prod.id, loc);
    await a.sync();
    await b.sync();
    await a.sync();

    for (final d in [a, b]) {
      final items = await (d.db.select(
        d.db.items,
      )..where((i) => i.locationId.equals(loc))).get();
      expect(items.length, 1, reason: 'device ${d.name} item count');
      expect(items.single.quantity, 7, reason: 'device ${d.name}');
    }
    expect(await b.dump(), await a.dump());
  }, skip: skip);

  test('3. last writer wins for the note, even if it syncs first', () async {
    final loc = await a.locations.create('$p Fridge', null);
    final prod = await a.products.create(name: '$p Milk');
    final item = (await a.items.addOne(prod.id, loc)).adjustments.single.itemId;
    await a.sync();
    await b.sync();

    await a.items.setNote(item, 'from A');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await b.items.setNote(item, 'from B (later)');

    // B's later edit reaches the server first; A's stale edit must lose.
    await b.sync();
    await a.sync();
    await b.sync();

    expect((await a.items.getById(item))!.note, 'from B (later)');
    expect((await b.items.getById(item))!.note, 'from B (later)');

    // And in the natural order: older edit syncs first, newer one wins.
    await a.items.setNote(item, 'A again');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await b.items.setNote(item, 'B again (later)');
    await a.sync();
    await b.sync();
    await a.sync();
    expect((await a.items.getById(item))!.note, 'B again (later)');
    expect((await b.items.getById(item))!.note, 'B again (later)');
  }, skip: skip);

  test('4. deleting the last item and then the location propagates', () async {
    final loc = await a.locations.create('$p Cellar', null);
    final loc2 = await a.locations.create('$p Attic', null);
    final prod = await a.products.create(name: '$p Jam');
    final item = (await a.items.addOne(prod.id, loc)).adjustments.single.itemId;
    final item2 = (await a.items.addOne(
      prod.id,
      loc2,
    )).adjustments.single.itemId;
    await a.sync();
    await b.sync();
    expect((await b.items.getById(item))!.deletedAt, isNull);

    // Explicit item delete, then location delete.
    await a.items.adjust(item, -1);
    await a.items.delete(item);
    await a.locations.delete(loc);
    // Second location: its out-of-stock item is tombstoned with it.
    await a.items.adjust(item2, -1);
    await a.locations.delete(loc2);
    await a.sync();
    await b.sync();

    for (final id in [loc, loc2]) {
      expect((await b.locations.getById(id))!.deletedAt, isNotNull);
    }
    for (final id in [item, item2]) {
      expect((await b.items.getById(id))!.deletedAt, isNotNull);
    }
    final live = await b.locations.listWithPaths();
    expect(live.where((l) => l.path.startsWith(p)), isEmpty);
    expect(await b.dump(), await a.dump());
  }, skip: skip);

  test('5. same barcode created offline on both devices is merged', () async {
    final bc = _barcode();
    final locA = await a.locations.create('$p Shelf A', null);
    final locB = await b.locations.create('$p Shelf B', null);
    final prodA = await a.products.create(name: '$p Tomatoes', barcode: bc);
    final prodB = await b.products.create(name: '$p Tomatoes B', barcode: bc);
    expect(prodA.id, isNot(prodB.id));
    await a.items.addOne(prodA.id, locA, qty: 2);
    await b.items.addOne(prodB.id, locB, qty: 4);

    await a.sync();
    await b.sync(); // B's product is reported as merged
    await a.sync();

    for (final d in [a, b]) {
      final items = await (d.db.select(
        d.db.items,
      )..where((i) => i.locationId.isIn([locA, locB]))).get();
      expect(items.length, 2, reason: d.name);
      expect(items.map((i) => i.productId).toSet(), {
        prodA.id,
      }, reason: 'all items point at the surviving product on ${d.name}');
      expect(items.map((i) => i.quantity).toList()..sort(), [2, 4]);
      final survivors = await (d.db.select(
        d.db.products,
      )..where((x) => x.barcode.equals(bc) & x.deletedAt.isNull())).get();
      expect(survivors.map((x) => x.id), [prodA.id], reason: d.name);
      expect((await d.products.findByBarcode(bc))!.id, prodA.id);
    }
    final loser = (await b.products.getById(prodB.id))!;
    expect(loser.mergedInto, prodA.id);
    expect(loser.deletedAt, isNotNull);
    expect(await b.dump(), await a.dump());
  }, skip: skip);

  test('6. a label code assigned on A resolves on B', () async {
    final loc = await a.locations.create('$p Labeled', null);
    final code = generateLocationCode();
    await a.locations.assignCode(loc, code);
    await a.sync();
    await b.sync();
    expect((await b.locations.findByCode(code))?.id, loc);

    // Conflicting code assigned offline on both: first sync wins, the loser
    // is rejected (code_conflict) and shows up in the sync issues.
    final locA = await a.locations.create('$p Mine A', null);
    final locB = await b.locations.create('$p Mine B', null);
    final shared = generateLocationCode();
    await a.locations.assignCode(locA, shared);
    await b.locations.assignCode(locB, shared);
    await a.sync();
    await b.engine.syncNow();
    final issues = await SyncIssuesRepo(b.db).issues();
    expect(issues.single.error, contains('code_conflict'));
    await SyncIssuesRepo(b.db).discardAll();
    await b.sync();
    expect((await b.locations.findByCode(shared))?.id, locA);
  }, skip: skip);

  test('7. resolveBarcode asks the server for household products', () async {
    final bc = _barcode();
    final prod = await a.products.create(name: '$p Lentils', barcode: bc);
    await a.sync();

    // B has not synced: the product is only known to the server.
    expect(await b.products.findByBarcode(bc), isNull);
    final r = await b.products.resolveBarcode(bc);
    expect(r, isNotNull);
    expect(r!.isKnownLocally, isFalse);
    expect(r.lookup!.name, '$p Lentils');
    expect(r.lookup!.source, 'household');
    expect(r.lookup!.barcode, bc);
    expect(await b.products.findByBarcode(bc), isNull, reason: 'no create');

    // Unknown everywhere (OFF is disabled on the test server).
    expect(await b.products.resolveBarcode(_barcode()), isNull);

    await b.sync();
    final local = await b.products.resolveBarcode(bc);
    expect(local!.isKnownLocally, isTrue);
    expect(local.local!.id, prod.id);
  }, skip: skip);

  test('8. adjustments sum correctly and history shows usernames', () async {
    final loc = await a.locations.create('$p Larder', null);
    final prod = await a.products.create(name: '$p Flour');
    final item = (await a.items.addOne(
      prod.id,
      loc,
      qty: 3,
    )).adjustments.single.itemId;
    await a.items.adjust(item, 2);
    await a.items.adjust(item, -1);
    await a.sync();
    await b.sync();
    await b.items.adjust(item, -2);
    await a.items.adjust(item, 0.5);
    await b.sync();
    await a.sync();
    await b.sync();

    for (final d in [a, b]) {
      expect((await d.items.getById(item))!.quantity, 2.5, reason: d.name);
      final history = await d.items.history(item);
      expect(history.length, 5, reason: d.name);
      final sum = history.fold<double>(0, (s, h) => s + h.adjustment.delta);
      expect(sum, 2.5, reason: d.name);
      final byUser = <String?, int>{};
      for (final h in history) {
        byUser[h.username] = (byUser[h.username] ?? 0) + 1;
      }
      expect(byUser, {adminName: 4, memberName: 1}, reason: d.name);
    }
    expect(await b.dump(), await a.dump());
  }, skip: skip);
}
