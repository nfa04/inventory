// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:home_inventory/app/theme.dart';
import 'package:home_inventory/core/prefs.dart';
import 'package:home_inventory/features/common/expiry.dart';
import 'package:home_inventory/features/common/item_row.dart';
import 'package:home_inventory/features/inventory/inventory_providers.dart';
import 'package:home_inventory/features/scan/code_scanner.dart';
import 'package:home_inventory/features/scan/scan_controller.dart';
import 'package:home_inventory/features/scan/scan_providers.dart';

import 'support.dart';
import 'ui_support.dart';

late String kitchen, pantry, tomatoes, beans;

/// Kitchen (Beans x1) > Pantry (Tomatoes x3, expiring first).
Future<void> _seed(TestEnv e) async {
  kitchen = await e.locations.create('Kitchen', null);
  pantry = await e.locations.create('Pantry', kitchen);
  final t = await e.products.create(name: 'Tomatoes', barcode: '111');
  final b = await e.products.create(name: 'Beans', barcode: '222');
  final now = DateTime.now();
  tomatoes = (await e.items.addOne(
    t.id,
    pantry,
    qty: 3,
    expiresOn: DateTime(now.year, now.month, now.day + 2),
  )).itemId;
  beans = (await e.items.addOne(b.id, kitchen)).itemId;
}

Finder _nav(String label) =>
    find.descendant(of: find.byType(NavigationBar), matching: find.text(label));

double _top(WidgetTester t, String text) => t.getTopLeft(find.text(text)).dy;

void main() {
  Future<double> qty(AppHarness h, String id) =>
      h.db((e) async => (await e.items.getById(id))!.quantity);

  testWidgets('search filters while typing and clears', (tester) async {
    final h = await AppHarness.start(tester, seed: _seed);
    expect(find.text('Tomatoes'), findsOneWidget);
    await h.type(const Key('inventorySearch'), 'bea');
    expect(find.text('Beans'), findsOneWidget);
    expect(find.text('Tomatoes'), findsNothing);
    await h.type(const Key('inventorySearch'), 'zzz');
    await h.tap(find.text('Clear search and filters'));
    expect(find.text('Tomatoes'), findsOneWidget);
    expect(find.text('zzz'), findsNothing);
    await h.stop();
  });

  testWidgets('sorting reorders the list and is remembered', (tester) async {
    final h = await AppHarness.start(tester, seed: _seed);
    expect(_top(tester, 'Beans'), lessThan(_top(tester, 'Tomatoes')));
    await h.tap(find.byKey(const Key('sortChip')));
    await h.tap(find.byKey(const ValueKey('sort-expiry')));
    expect(_top(tester, 'Tomatoes'), lessThan(_top(tester, 'Beans')));
    final prefs = h.container.read(uiPrefsProvider);
    expect(prefs.inventorySort, ItemSort.expiry);
    await h.stop();
  });

  testWidgets('quick taps on a row are undone together', (tester) async {
    final h = await AppHarness.start(tester, seed: _seed);
    final minus = find.byKey(ValueKey('minus-$tomatoes'));
    await tester.tap(minus);
    await tester.tap(minus);
    await tester.tap(minus);
    await tester.tap(minus); // one more than there are
    await h.settle();
    expect(await qty(h, tomatoes), 0);
    expect(find.text('−3 Tomatoes'), findsOneWidget);
    expect(find.byKey(ValueKey('item-$tomatoes')), findsNothing); // ran out
    await h.tap(find.text('Undo'));
    expect(await qty(h, tomatoes), 3);
    expect(find.byKey(ValueKey('item-$tomatoes')), findsOneWidget);

    // A new change after the undo starts from scratch.
    await h.tap(find.byKey(ValueKey('plus-$tomatoes')));
    expect(find.text('+1 Tomatoes'), findsOneWidget);
    // The message goes away by itself.
    await tester.pump(const Duration(seconds: 6));
    await h.settle();
    expect(find.text('Undo'), findsNothing);
    await h.stop();
  });

  testWidgets('a move ends the shared undo', (tester) async {
    final h = await AppHarness.start(tester, seed: _seed);
    await h.tap(find.byKey(ValueKey('item-$tomatoes')));
    await h.tap(find.byKey(const Key('qtyMinus')));
    expect(find.text('−1 Tomatoes'), findsOneWidget);
    await h.tap(find.byKey(const Key('moveItem')));
    await h.tap(find.text('Kitchen').last);
    await h.tap(find.byKey(const Key('dialogConfirm')));
    expect(find.text('Moved Tomatoes to Kitchen'), findsOneWidget);
    await h.tap(find.byKey(const Key('qtyMinus')));
    expect(find.text('−1 Tomatoes'), findsOneWidget);
    await h.tap(find.text('Undo'));
    expect(await qty(h, tomatoes), 2);
    await h.stop();
  });

  testWidgets('only one undo is offered across pages', (tester) async {
    final h = await AppHarness.start(tester, seed: _seed);
    await h.tap(find.byKey(ValueKey('item-$tomatoes')));
    await h.tap(find.byKey(const Key('qtyMinus')));
    await h.tap(find.byType(BackButton));
    await h.tap(find.byKey(ValueKey('minus-$tomatoes')));
    expect(await qty(h, tomatoes), 1);
    expect(find.text('Undo'), findsOneWidget);
    expect(find.text('−1 Tomatoes'), findsOneWidget);
    await h.tap(find.text('Undo'));
    expect(await qty(h, tomatoes), 2);
    await h.stop();
  });

  for (final (name, size, keyboard) in [
    ('landscape phone', const Size(800, 360), 0.0),
    ('small phone with keyboard', const Size(360, 640), 280.0),
  ]) {
    testWidgets('$name: scan fits, settings reachable', (tester) async {
      final h = await AppHarness.start(tester, size: size, seed: _seed);
      await h.tap(find.text('Scan').first);
      h.container.read(scanControllerProvider)
        ..mode = ScanMode.add
        ..setActiveLocation((await h.db((e) => e.locations.getById(pantry)))!);
      await h.settle();
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
      await tester.enterText(find.byKey(const Key('manualCodeField')), '222');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await h.settle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('lastScanCard')), findsOneWidget);
      final field = tester.getRect(find.byKey(const Key('manualCodeField')));
      expect(field.bottom, lessThanOrEqualTo(size.height - keyboard));
      expect(find.byKey(const Key('undoScan')).hitTestable(), findsOneWidget);
      tester.view.viewInsets = FakeViewPadding.zero;
      await h.settle();
      await tester.tap(find.byKey(const Key('settingsButton')));
      await h.settle();
      expect(find.text('Appearance', skipOffstage: false), findsOneWidget);
      await h.stop();
    });
  }

  testWidgets('tapping any location opens it, inventory filter untouched', (
    tester,
  ) async {
    final h = await AppHarness.start(tester, seed: _seed);
    await h.tap(_nav('Locations'));
    await h.tap(find.byKey(ValueKey('loc-$kitchen'))); // has children
    expect(find.byKey(const Key('scanHere')), findsOneWidget);
    expect(find.text('Beans'), findsOneWidget);
    expect(find.text('Tomatoes'), findsOneWidget); // from the pantry
    await h.tap(find.byKey(const Key('withSub')));
    expect(find.text('Tomatoes'), findsNothing);

    await h.tap(find.byKey(ValueKey('sub-$pantry'))); // no children
    expect(find.text('Tomatoes'), findsOneWidget);
    expect(find.text('Beans'), findsNothing);
    expect(h.container.read(inventoryFilterProvider).locationId, isNull);
    await h.stop();
  });

  testWidgets('scan into here preselects the location', (tester) async {
    final h = await AppHarness.start(tester, seed: _seed);
    await h.tap(_nav('Locations'));
    await h.tap(find.byKey(ValueKey('loc-$pantry')));
    await h.tap(find.byKey(const Key('scanHere')));
    expect(find.text('Adding to'), findsOneWidget);
    expect(find.text('Kitchen › Pantry'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('manualCodeField')), '222');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await h.settle();
    expect(find.byKey(const Key('lastScanCard')), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    await h.tap(find.byKey(const Key('undoScan')));
    expect(find.byKey(const Key('lastScanCard')), findsNothing);
    await h.stop();
  });

  testWidgets('scanner is released while another tab or page is shown', (
    tester,
  ) async {
    final h = await AppHarness.start(tester, seed: _seed);
    bool active() => tester
        .widget<CodeScanner>(find.byType(CodeScanner, skipOffstage: false))
        .active;
    await h.tap(_nav('Scan'));
    expect(active(), isTrue);
    await h.tap(_nav('Inventory'));
    expect(active(), isFalse);
    await h.tap(_nav('Scan'));
    expect(active(), isTrue);
    await h.tap(find.byKey(const Key('settingsButton')));
    expect(active(), isFalse);
    await h.stop();
  });

  testWidgets('first run: location, then an item without a barcode', (
    tester,
  ) async {
    final h = await AppHarness.start(tester);
    await h.tap(find.byKey(const Key('firstLocation')));
    await h.type(const Key('newLocationName'), 'Fridge');
    await h.tap(find.byKey(const Key('newLocationSave')));

    await h.tap(find.byKey(const Key('addItem')));
    await h.type(const Key('addItemName'), 'Soup');
    await h.tap(find.byKey(const Key('addItemSave')));
    expect(find.text('Choose a location first.'), findsOneWidget);

    // Creating a location inside the picker selects it right away.
    await h.tap(find.byKey(const Key('addItemLocation')));
    await h.tap(find.byKey(const Key('pickerNewLocation')));
    await h.type(const Key('newLocationName'), 'Freezer');
    await h.tap(find.byKey(const Key('newLocationSave')));
    expect(find.text('Freezer'), findsOneWidget);

    await h.type(const Key('addItemQty'), '2,5');
    await h.tap(find.byKey(const Key('addItemSave')));
    expect(find.text('+2.5 Soup in Freezer'), findsOneWidget);
    final all = await h.db((e) => e.items.watchItems().first);
    expect(all.single.quantity, 2.5);
    expect(all.single.locationPath, 'Freezer');
    await h.stop();
  });

  testWidgets('adding to stock counted in another unit is refused', (
    tester,
  ) async {
    final h = await AppHarness.start(
      tester,
      seed: (e) async {
        final l = await e.locations.create('Pantry', null);
        final p = await e.products.create(name: 'Flour');
        await e.items.addOne(p.id, l, qty: 500, unit: 'g');
      },
    );
    // Weighed stock has no −/+ on the row; the amount itself is the button.
    expect(find.byIcon(Icons.remove), findsNothing);
    expect(find.text('500 g'), findsOneWidget);
    await h.tap(find.byKey(const Key('addItem')));
    await h.type(const Key('addItemName'), 'flour');
    await h.tap(find.byKey(const Key('addItemLocation')));
    await h.tap(find.text('Pantry').last);
    await h.tap(find.byKey(const Key('addItemSave')));
    expect(find.byKey(const Key('addItemError')), findsOneWidget);
    await h.type(const Key('addItemQty'), '250');
    await h.tap(find.byKey(const Key('addItemSave')));
    final all = await h.db((e) => e.items.watchItems().first);
    expect(all.single.quantity, 750); // same product and entry
    await h.stop();
  });

  testWidgets('an "Unknown" product can be renamed, an item deleted', (
    tester,
  ) async {
    late String id;
    final h = await AppHarness.start(
      tester,
      seed: (e) async {
        final l = await e.locations.create('Pantry', null);
        final p = await e.products.create(name: 'Unknown 999', barcode: '999');
        id = (await e.items.addOne(p.id, l, qty: 2)).itemId;
      },
    );
    await h.tap(find.byKey(ValueKey('item-$id')));
    await h.tap(find.byKey(const Key('editProduct')));
    await h.type(const Key('editName'), 'Lentils');
    await h.tap(find.byKey(const Key('editSave')));
    expect(find.text('Lentils'), findsOneWidget);

    await h.tap(find.byKey(const Key('qtyValue')));
    await h.type(const Key('dialogField'), '7');
    await h.tap(find.byKey(const Key('dialogConfirm')));
    expect(await qty(h, id), 7);

    await h.tap(find.byKey(const Key('deleteItem')));
    await h.tap(find.byKey(const Key('confirmDelete')));
    expect(find.text('Nothing in stock'), findsOneWidget);
    await h.stop();
  });

  testWidgets('expiring: badge and "Used one"', (tester) async {
    final h = await AppHarness.start(tester, seed: _seed);
    expect(find.widgetWithText(Badge, '1'), findsWidgets);
    await h.tap(_nav('Expiring'));
    await h.tap(find.byKey(ValueKey('used-$tomatoes')));
    expect(await qty(h, tomatoes), 2);
    await h.stop();
  });

  testWidgets('wide layout: table headers sort, rows select, groups work', (
    tester,
  ) async {
    final h = await AppHarness.start(
      tester,
      size: const Size(1300, 900),
      seed: _seed,
    );
    expect(find.byKey(const Key('inventoryTable')), findsOneWidget);
    await h.tap(find.byKey(const ValueKey('header-quantity')));
    expect(_top(tester, 'Beans'), lessThan(_top(tester, 'Tomatoes')));
    await h.tap(find.byKey(const ValueKey('header-quantity')));
    expect(_top(tester, 'Tomatoes'), lessThan(_top(tester, 'Beans')));
    await h.tap(find.text('Beans'));
    expect(find.byKey(const Key('qtyValue')), findsOneWidget);
    await h.tap(find.byKey(const Key('moreChip')));
    await h.tap(find.byKey(const Key('groupToggle')).first);
    expect(find.byKey(const Key('inventoryTable')), findsNothing);
    expect(h.container.read(uiPrefsProvider).inventoryGrouped, isTrue);
    await h.stop();
  });

  testWidgets('wide layout: details open beside the table and close', (
    tester,
  ) async {
    final h = await AppHarness.start(
      tester,
      size: const Size(1300, 900),
      seed: _seed,
    );
    final table = find.byKey(const Key('inventoryTable'));
    final full = tester.getSize(table).width;
    expect(find.byKey(const Key('closePane')), findsNothing);
    await h.tap(find.byKey(ValueKey('item-$beans')));
    expect(find.byKey(const Key('qtyValue')), findsOneWidget);
    expect(tester.getSize(table).width, lessThan(full)); // still a table
    await h.tap(find.byKey(const Key('closePane')));
    expect(find.byKey(const Key('qtyValue')), findsNothing);
    expect(tester.getSize(table).width, full);
    await h.stop();
  });

  testWidgets('narrower window: the table stays, an item opens as a page', (
    tester,
  ) async {
    final h = await AppHarness.start(
      tester,
      size: const Size(1000, 900),
      seed: _seed,
    );
    expect(find.byKey(const Key('inventoryTable')), findsOneWidget);
    await h.tap(find.byKey(ValueKey('item-$beans')));
    expect(find.byKey(const Key('closePane')), findsNothing);
    expect(find.byType(BackButton), findsOneWidget);
    await h.stop();
  });

  testWidgets('the add button hides while scrolling down', (tester) async {
    final h = await AppHarness.start(
      tester,
      seed: (e) async {
        final l = await e.locations.create('Pantry', null);
        for (var i = 10; i < 30; i++) {
          final p = await e.products.create(name: 'Product $i');
          await e.items.addOne(p.id, l);
        }
      },
    );
    final add = find.byKey(const Key('addItem'));
    expect(add, findsOneWidget);
    await tester.drag(find.text('Product 14'), const Offset(0, -200));
    await h.settle();
    expect(add, findsNothing);
    await tester.drag(find.text('Product 16'), const Offset(0, 60));
    await h.settle();
    expect(add, findsOneWidget);

    // Hidden, then a search leaves nothing to scroll: it must come back.
    await tester.drag(find.text('Product 16'), const Offset(0, -200));
    await h.settle();
    expect(add, findsNothing);
    await h.type(const Key('inventorySearch'), 'Product 29');
    expect(add, findsOneWidget);
    await h.stop();
  });

  testWidgets('the add sheet covers the navigation bar', (tester) async {
    final h = await AppHarness.start(tester, seed: _seed);
    await h.tap(find.byKey(const Key('addItem')));
    expect(find.byKey(const Key('addItemName')), findsOneWidget);
    expect(_nav('Locations').hitTestable(), findsNothing);
    await h.stop();
  });

  testWidgets('opening an item after visiting several tabs', (tester) async {
    final h = await AppHarness.start(tester, seed: _seed);
    await h.tap(_nav('Locations'));
    await h.tap(_nav('Inventory'));
    await h.tap(find.byKey(ValueKey('item-$beans')));
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('qtyValue')), findsOneWidget);
    await h.stop();
  });

  testWidgets('the navigation rail follows window resizing', (tester) async {
    final h = await AppHarness.start(
      tester,
      size: const Size(1300, 900),
      seed: _seed,
    );
    double rail() => tester.getSize(find.byType(NavigationRail)).width;
    final wide = rail();
    expect(find.text('Settings'), findsOneWidget);
    tester.view.physicalSize = const Size(1000, 900);
    await h.settle();
    expect(find.text('Settings'), findsNothing);
    expect(rail(), lessThan(wide - 50)); // not held open by its header
    tester.view.physicalSize = const Size(1300, 900);
    await h.settle();
    expect(find.text('Settings'), findsOneWidget);
    expect(rail(), wide);
    expect(tester.takeException(), isNull);
    await h.stop();
  });

  test('cards stand out from the page with system colours too', () {
    for (final b in Brightness.values) {
      final system = ColorScheme.fromSeed(
        seedColor: const Color(0xFF7B1FA2),
        brightness: b,
      );
      for (final t in [buildTheme(b), buildTheme(b, system)]) {
        expect(t.cardTheme.color, isNot(t.scaffoldBackgroundColor));
      }
      expect(buildTheme(b, system).colorScheme.primary, system.primary);
    }
  });

  test('expiry wording and shortened places', () {
    expect(expiryLabel(30), 'In 30 d');
    expect(expiryLabel(31), 'In 1 month');
    expect(expiryLabel(199), 'In 7 months');
    expect(expiryLabel(400), 'In 13 months');
    expect(expiryLabel(1100), 'In 3 years');
    expect(expiryLabel(-30), 'Expired 30 d ago');
    expect(expiryLabel(-45), 'Expired 1 month ago');
    expect(expiryLabel(-400), 'Expired 13 months ago');
    expect(rowPath('Kitchen › Pantry'), 'Kitchen › Pantry');
    expect(rowPath('House › Kitchen › Pantry › Box'), '… › Pantry › Box');
    expect(
      rowPath('Kitchen › Pantry › Box', within: 'Kitchen'),
      'Pantry › Box',
    );
    expect(
      rowPath('Kitchenette › Box', within: 'Kitchen'),
      'Kitchenette › Box',
    );
    final now = DateTime(2026, 3, 1, 12);
    expect(formatWhen(DateTime(2026, 3, 1, 9, 5), now: now), 'Today 09:05');
    expect(
      formatWhen(DateTime(2026, 2, 28, 9, 5), now: now),
      'Yesterday 09:05',
    );
    expect(formatWhen(DateTime(2025, 2, 28, 9, 5), now: now), contains('2025'));
  });
}
