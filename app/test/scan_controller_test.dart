// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter_test/flutter_test.dart';
import 'package:home_inventory/core/models.dart';
import 'package:home_inventory/core/prefs.dart';
import 'package:home_inventory/data/db/database.dart';
import 'package:home_inventory/data/repos/product_repo.dart';
import 'package:home_inventory/features/scan/scan_controller.dart';

import 'support.dart';

/// ProductRepo whose server lookup is faked.
class _Env {
  _Env({this.lookup}) : env = TestEnv() {
    now = DateTime(2026, 12, 2, 12);
    products = _FakeLookupRepo(env, lookup);
    c = ScanController(
      locations: env.locations,
      products: products,
      items: env.items,
      expiryMode: ExpiryPromptMode.never,
      now: () => now,
    );
  }
  final TestEnv env;
  final ProductLookupData? lookup;
  late final ProductRepo products;
  late final ScanController c;
  late DateTime now;
}

class _FakeLookupRepo extends ProductRepo {
  _FakeLookupRepo(TestEnv e, this.data) : super(e.ctx, null);
  final ProductLookupData? data;
  @override
  Future<BarcodeResolution?> resolveBarcode(String barcode) async {
    final local = await findByBarcode(barcode);
    if (local != null) return BarcodeResolution.local(local);
    final d = data;
    return d == null ? null : BarcodeResolution.remote(d);
  }
}

void main() {
  late _Env t;
  late String pantry;
  late String shelf;
  late Product tomato;

  Future<void> setUpEnv({ProductLookupData? lookup}) async {
    t = _Env(lookup: lookup);
    pantry = await t.env.locations.create('Pantry', null);
    shelf = await t.env.locations.create('Shelf 2', pantry);
    await t.env.locations.assignCode(pantry, 'INVLOC:AAAAAA');
    await t.env.locations.assignCode(shelf, 'STICKER-42');
    tomato = await t.env.products.create(name: 'Tomatoes', barcode: '111');
  }

  tearDown(() => t.env.close());

  Future<double> qtyAt(String productId, String locId) async {
    final v = await t.env.items.watchItems(locationId: locId).first;
    return v
        .where((e) => e.product.id == productId && e.item.locationId == locId)
        .fold<double>(0.0, (s, e) => s + e.quantity);
  }

  test(
    'location code switches the active location (also foreign codes)',
    () async {
      await setUpEnv();
      final r = await t.c.handleCode('INVLOC:AAAAAA');
      expect(r, isA<LocationActivated>());
      expect(t.c.activeLocation!.id, pantry);
      expect(t.c.activePath, 'Pantry');
      t.now = t.now.add(const Duration(seconds: 3));
      await t.c.handleCode('STICKER-42');
      expect(t.c.activeLocation!.id, shelf);
      expect(t.c.activePath, 'Pantry › Shelf 2');
    },
  );

  test('unassigned generated label code is reported, not a product', () async {
    await setUpEnv();
    final r = await t.c.handleCode('INVLOC:ZZZZZZ');
    expect(r, isA<LocationCodeUnknown>());
  });

  test('no active location: asks, never auto-assigns, then resumes', () async {
    await setUpEnv();
    final r = await t.c.handleCode('111');
    expect(r, isA<NeedLocation>());
    expect(await t.env.items.watchItems().first, isEmpty);
    expect(await t.c.resumePending(), isNull); // still no location

    await t.c.setActiveLocation((await t.env.locations.getById(pantry))!);
    final r2 = await t.c.resumePending();
    expect(r2, isA<ScanApplied>());
    expect(await qtyAt(tomato.id, pantry), 1);
    expect(await t.c.resumePending(), isNull); // consumed
  });

  test('add increments, remove decrements, message format', () async {
    await setUpEnv();
    await t.c.handleCode('INVLOC:AAAAAA');
    var r = await t.c.handleCode('111') as ScanApplied;
    expect(r.message, '+1 Tomatoes (1)');
    t.now = t.now.add(const Duration(seconds: 2));
    r = await t.c.handleCode('111') as ScanApplied;
    expect(r.message, '+1 Tomatoes (2)');
    expect(await qtyAt(tomato.id, pantry), 2);

    t.c.mode = ScanMode.remove;
    t.now = t.now.add(const Duration(seconds: 2));
    r = await t.c.handleCode('111') as ScanApplied;
    expect(r.message, '−1 Tomatoes (1)');
    expect(await qtyAt(tomato.id, pantry), 1);

    t.now = t.now.add(const Duration(seconds: 2));
    await t.c.handleCode('111');
    t.now = t.now.add(const Duration(seconds: 2));
    final none = await t.c.handleCode('111');
    expect(none, isA<NothingToApply>());
  });

  test('move brings one unit from another location here', () async {
    await setUpEnv();
    await t.env.items.addOne(tomato.id, pantry, qty: 2);
    await t.c.handleCode('STICKER-42'); // active = shelf
    t.c.mode = ScanMode.move;
    t.now = t.now.add(const Duration(seconds: 2));
    final r = await t.c.handleCode('111');
    expect(r, isA<ScanApplied>());
    expect((r as ScanApplied).message, 'Moved Tomatoes to Shelf 2');
    expect(await qtyAt(tomato.id, shelf), 1);
    expect(await qtyAt(tomato.id, pantry), 1);

    // nothing left elsewhere after moving the last one
    t.now = t.now.add(const Duration(seconds: 2));
    await t.c.handleCode('111');
    t.now = t.now.add(const Duration(seconds: 2));
    expect(await t.c.handleCode('111'), isA<NothingToApply>());
    expect(await qtyAt(tomato.id, shelf), 2);
  });

  test(
    'debounce: same code within 1.5s is ignored, other codes are not',
    () async {
      await setUpEnv();
      await t.c.handleCode('INVLOC:AAAAAA');
      t.now = t.now.add(const Duration(seconds: 2));
      expect(await t.c.handleCode('111'), isA<ScanApplied>());
      t.now = t.now.add(const Duration(milliseconds: 500));
      expect(await t.c.handleCode('111'), isA<ScanIgnored>());
      expect(await qtyAt(tomato.id, pantry), 1);
      t.now = t.now.add(const Duration(milliseconds: 1100));
      expect(await t.c.handleCode('111'), isA<ScanApplied>());
      expect(await qtyAt(tomato.id, pantry), 2);
      // a different code right away is not debounced
      expect(await t.c.handleCode('STICKER-42'), isA<LocationActivated>());
    },
  );

  test('paused ignores scans', () async {
    await setUpEnv();
    t.c.paused = true;
    expect(await t.c.handleCode('INVLOC:AAAAAA'), isA<ScanIgnored>());
    expect(t.c.activeLocation, isNull);
  });

  test('undo reverts the last scan, including quantity changes', () async {
    await setUpEnv();
    await t.c.handleCode('INVLOC:AAAAAA');
    await t.c.handleCode('111');
    expect(await t.c.setLastQuantity(6), '+6 Tomatoes (6)');
    expect(await qtyAt(tomato.id, pantry), 6);
    expect(t.c.lastQuantity, 6);
    expect(await t.c.setLastQuantity(4), '+4 Tomatoes (4)');
    expect(await qtyAt(tomato.id, pantry), 4);
    expect(await t.c.undoLast(), isTrue);
    expect(await qtyAt(tomato.id, pantry), 0);
    expect(await t.c.undoLast(), isFalse);
    expect(t.c.canUndo, isFalse);
  });

  test('undo of remove puts the unit back; remove quantity can grow', () async {
    await setUpEnv();
    await t.env.items.addOne(tomato.id, pantry, qty: 5);
    await t.c.handleCode('INVLOC:AAAAAA');
    t.c.mode = ScanMode.remove;
    await t.c.handleCode('111');
    expect(await t.c.setLastQuantity(3), '−3 Tomatoes (2)');
    expect(await qtyAt(tomato.id, pantry), 2);
    await t.c.undoLast();
    expect(await qtyAt(tomato.id, pantry), 5);
  });

  test('unknown barcode is not offered for creation in remove/move', () async {
    await setUpEnv(
      lookup: const ProductLookupData(barcode: '999', name: 'Nutella'),
    );
    await t.c.handleCode('INVLOC:AAAAAA');
    for (final m in [ScanMode.remove, ScanMode.move]) {
      t.c.mode = m;
      t.now = t.now.add(const Duration(seconds: 2));
      final r = await t.c.handleCode('999');
      expect((r as NothingToApply).message, '999 is not in your inventory');
    }
  });

  test(
    'changing the count uses the place of the scan, not a new one',
    () async {
      await setUpEnv();
      await t.env.items.addOne(tomato.id, pantry, qty: 3);
      await t.env.items.addOne(tomato.id, shelf, qty: 5);
      await t.c.handleCode('INVLOC:AAAAAA');
      t.c.mode = ScanMode.remove;
      await t.c.handleCode('111');
      await t.c.handleCode('STICKER-42'); // now somewhere else
      expect(await t.c.setLastQuantity(2), '−2 Tomatoes (1)');
      expect(await qtyAt(tomato.id, shelf), 5);
      expect(t.c.lastPath, 'Pantry');
      // Asking for more than is left removes only what is there.
      expect(await t.c.setLastQuantity(10), '−3 Tomatoes (0)');
      expect(t.c.lastQuantity, 3);
      expect(t.c.lastTotal, 0);
      await t.c.undoLast();
      expect(await qtyAt(tomato.id, pantry), 3);
    },
  );

  test('unknown barcode: lookup prefill, create, then add', () async {
    await setUpEnv(
      lookup: const ProductLookupData(
        barcode: '999',
        name: 'Nutella',
        brand: 'Ferrero',
        imageUrl: 'http://x/y.jpg',
        defaultUnit: 'g',
      ),
    );
    await t.c.handleCode('INVLOC:AAAAAA');
    final r = await t.c.handleCode('999');
    expect(r, isA<NeedProductDetails>());
    final nd = r as NeedProductDetails;
    expect(nd.lookup!.name, 'Nutella');
    expect(
      await t.env.products.findByBarcode('999'),
      isNull,
    ); // not created yet
    final done = await t.c.createProductAndApply(
      barcode: '999',
      name: nd.lookup!.name,
      brand: nd.lookup!.brand,
      imageUrl: nd.lookup!.imageUrl,
      unit: nd.lookup!.defaultUnit,
      fromOff: true,
    );
    expect((done as ScanApplied).message, '+1 Nutella (1)');
    final p = (await t.env.products.findByBarcode('999'))!;
    expect(p.source, 'off');
    expect(p.defaultUnit, 'g');
    // now known: next scan resolves locally
    t.now = t.now.add(const Duration(seconds: 2));
    expect(await t.c.handleCode('999'), isA<ScanApplied>());
  });

  test('unknown barcode, nothing found: manual / Unknown default', () async {
    await setUpEnv();
    await t.c.handleCode('INVLOC:AAAAAA');
    final r = await t.c.handleCode('4012345678901') as NeedProductDetails;
    expect(r.lookup, isNull);
    final done = await t.c.createProductAndApply(
      barcode: r.barcode,
      name: 'Unknown ${r.barcode}',
    );
    expect((done as ScanApplied).message, '+1 Unknown 4012345678901 (1)');
    final bad = await t.c.createProductAndApply(barcode: '5', name: '  ');
    expect(bad, isA<ScanFailed>());
  });

  group('expiry prompt', () {
    test('never', () async {
      await setUpEnv();
      await t.c.handleCode('INVLOC:AAAAAA');
      expect(await t.c.handleCode('111'), isA<ScanApplied>());
    });

    test('always asks before adding; confirm sets the date', () async {
      await setUpEnv();
      t.c.expiryMode = ExpiryPromptMode.always;
      await t.c.handleCode('INVLOC:AAAAAA');
      final r = await t.c.handleCode('111');
      expect(r, isA<NeedExpiry>());
      expect(await qtyAt(tomato.id, pantry), 0);
      final d = DateTime(2027, 1, 5);
      final done = await t.c.confirmExpiry((r as NeedExpiry).product, d);
      expect(done, isA<ScanApplied>());
      final v = (await t.env.items.watchItems().first).single;
      expect(v.item.expiresOn, '2027-01-05');
      // skip => no date, separate item row
      await t.c.confirmExpiry(tomato, null);
      expect((await t.env.items.watchItems().first).length, 2);
    });

    test('new products only: asks for new, not for known', () async {
      await setUpEnv();
      t.c.expiryMode = ExpiryPromptMode.newProducts;
      await t.c.handleCode('INVLOC:AAAAAA');
      expect(await t.c.handleCode('111'), isA<ScanApplied>());
      final created = await t.c.createProductAndApply(
        barcode: '222',
        name: 'Milk',
      );
      expect(created, isA<NeedExpiry>());
      expect((created as NeedExpiry).isNewProduct, isTrue);
    });

    test('remove and move never prompt', () async {
      await setUpEnv();
      t.c.expiryMode = ExpiryPromptMode.always;
      await t.env.items.addOne(tomato.id, pantry, qty: 2);
      await t.c.handleCode('STICKER-42');
      t.c.mode = ScanMode.remove;
      t.now = t.now.add(const Duration(seconds: 2));
      expect(await t.c.handleCode('111'), isA<NothingToApply>());
      t.c.mode = ScanMode.move;
      t.now = t.now.add(const Duration(seconds: 2));
      expect(await t.c.handleCode('111'), isA<ScanApplied>());
    });
  });

  test('restoreLocation ignores deleted locations', () async {
    await setUpEnv();
    final gone = await t.env.locations.create('Gone', null);
    await t.env.locations.delete(gone);
    await t.c.restoreLocation(gone);
    expect(t.c.activeLocation, isNull);
    await t.c.restoreLocation(shelf);
    expect(t.c.activeLocation!.id, shelf);
  });
}
