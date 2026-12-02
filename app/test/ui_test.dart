// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show LicenseRegistry;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:home_inventory/app/adaptive_scaffold.dart';
import 'package:home_inventory/core/auth_store.dart';
import 'package:home_inventory/core/font_licenses.dart';
import 'package:home_inventory/core/prefs.dart';
import 'package:home_inventory/core/providers.dart';
import 'package:home_inventory/data/sync/sync_engine.dart';
import 'package:home_inventory/features/auth/login_screen.dart';
import 'package:home_inventory/features/common/expiry.dart';
import 'package:home_inventory/features/inventory/expiring_screen.dart';
import 'package:home_inventory/features/inventory/inventory_screen.dart';
import 'package:home_inventory/features/locations/label_pdf.dart';
import 'package:home_inventory/features/scan/code_scanner.dart';
import 'package:home_inventory/features/settings/settings_screen.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support.dart';

Future<Widget> _app(TestEnv env, Widget home) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  return ProviderScope(
    overrides: [
      databaseProvider.overrideWithValue(env.db),
      authStoreProvider.overrideWithValue(AuthStore(MemoryKeyValueStore())),
      sharedPreferencesProvider.overrideWithValue(prefs),
      syncStatusProvider.overrideWith(
        (ref) => Stream.value(const SyncStatus(pendingCount: 2)),
      ),
    ],
    child: MaterialApp(home: home),
  );
}

void main() {
  group('login form', () {
    testWidgets('validates empty fields', (tester) async {
      final env = TestEnv();
      addTearDown(env.close);
      await tester.pumpWidget(await _app(env, const LoginScreen()));
      await tester.tap(find.byKey(const Key('loginButton')));
      await tester.pump();
      expect(find.text('Enter the server address'), findsOneWidget);
      expect(find.text('Enter your username'), findsOneWidget);
      expect(find.text('Enter your password'), findsOneWidget);
    });

    testWidgets('rejects a malformed server address', (tester) async {
      final env = TestEnv();
      addTearDown(env.close);
      await tester.pumpWidget(await _app(env, const LoginScreen()));
      await tester.enterText(find.byKey(const Key('serverField')), 'ftp://x');
      await tester.enterText(find.byKey(const Key('usernameField')), 'noel');
      await tester.enterText(find.byKey(const Key('passwordField')), 'secret');
      await tester.tap(find.byKey(const Key('loginButton')));
      await tester.pump();
      expect(find.text('Use an http:// or https:// address'), findsOneWidget);
      expect(find.text('Enter your username'), findsNothing);
    });

    test('validateServerUrl', () {
      expect(validateServerUrl(''), isNotNull);
      expect(validateServerUrl('inventory.local:8080'), isNull);
      expect(validateServerUrl('https://inv.example.org'), isNull);
      expect(validateServerUrl('http://'), isNotNull);
    });
  });

  group('inventory list', () {
    testWidgets('renders items from an in-memory DB', (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final env = TestEnv();
      await tester.runAsync(() async {
        final loc = await env.locations.create('Pantry', null);
        final tomato = await env.products.create(
          name: 'Tomatoes',
          barcode: '1',
          brand: 'Hortus',
        );
        final beans = await env.products.create(name: 'Beans', barcode: '2');
        await env.items.addOne(tomato.id, loc, qty: 3);
        await env.items.addOne(beans.id, loc);
      });
      await tester.pumpWidget(await _app(env, const InventoryScreen()));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump();
      expect(find.text('Tomatoes'), findsOneWidget);
      expect(find.text('Beans'), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
      expect(find.text('Pantry'), findsWidgets);
      // sync badge with pending count
      expect(find.byKey(const Key('syncIndicator')), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 10));
    });
  });

  group('adaptive scaffold', () {
    Widget host(double width) => MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(size: Size(width, 900)),
        child: AdaptiveScaffold(
          destinations: const [
            AppDestination('One', Icons.looks_one_outlined, Icons.looks_one),
            AppDestination('Two', Icons.looks_two_outlined, Icons.looks_two),
          ],
          selectedIndex: 0,
          onSelected: (_) {},
          body: const Text('body'),
        ),
      ),
    );

    for (final c in [
      (400.0, 'NavigationBar'),
      (700.0, 'NavigationRail'),
      (1400.0, 'extended NavigationRail'),
    ]) {
      testWidgets('width ${c.$1} -> ${c.$2}', (tester) async {
        tester.view.physicalSize = Size(c.$1, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(host(c.$1));
        final bar = find.byType(NavigationBar);
        final rail = find.byType(NavigationRail);
        if (c.$1 < 600) {
          expect(bar, findsOneWidget);
          expect(rail, findsNothing);
        } else {
          expect(bar, findsNothing);
          expect(rail, findsOneWidget);
          expect(tester.widget<NavigationRail>(rail).extended, c.$1 >= 1200);
        }
        expect(find.text('body'), findsOneWidget);
      });
    }

    test('window size classes', () {
      expect(windowSizeFor(599), WindowSize.compact);
      expect(windowSizeFor(600), WindowSize.medium);
      expect(windowSizeFor(839), WindowSize.medium);
      expect(windowSizeFor(840), WindowSize.expanded);
    });
  });

  group('expiry chips', () {
    testWidgets('label and color follow urgency', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                ExpiryChip(days: -2),
                ExpiryChip(days: 0),
                ExpiryChip(days: 6),
                ExpiryChip(days: 30),
              ],
            ),
          ),
        ),
      );
      expect(find.text('Expired 2 d ago'), findsOneWidget);
      expect(find.text('Expires today'), findsOneWidget);
      expect(find.text('In 6 d'), findsOneWidget);
      expect(find.text('In 30 d'), findsOneWidget);
      final cs = Theme.of(tester.element(find.text('In 6 d'))).colorScheme;
      Color? bg(String t) => tester
          .widget<Chip>(
            find.ancestor(of: find.text(t), matching: find.byType(Chip)),
          )
          .backgroundColor;
      expect(bg('Expired 2 d ago'), cs.errorContainer);
      expect(bg('In 6 d'), cs.tertiaryContainer);
      expect(bg('In 30 d'), cs.surfaceContainerHighest);
    });

    test('urgency buckets', () {
      expect(expiryUrgency(-1), ExpiryUrgency.expired);
      expect(expiryUrgency(0), ExpiryUrgency.soon);
      expect(expiryUrgency(3), ExpiryUrgency.soon);
      expect(expiryUrgency(4), ExpiryUrgency.week);
      expect(expiryUrgency(7), ExpiryUrgency.week);
      expect(expiryUrgency(8), ExpiryUrgency.later);
    });

    testWidgets('expiring list groups expired / soon / this week', (
      tester,
    ) async {
      final env = TestEnv();
      final today = DateTime(2026, 12, 2);
      late final List<dynamic> views;
      await tester.runAsync(() async {
        final loc = await env.locations.create('Fridge', null);
        Future<void> add(String n, DateTime d) async {
          final p = await env.products.create(name: n, barcode: n);
          await env.items.addOne(p.id, loc, expiresOn: d);
        }

        await add('Old milk', DateTime(2026, 11, 30));
        await add('Yogurt', DateTime(2026, 12, 4));
        await add('Cheese', DateTime(2026, 12, 8));
        await add('Wine', DateTime(2027, 6, 1)); // not within 7 days
        views = await env.items.watchExpiring(7, today: today).first;
      });
      expect(views.length, 3);
      await tester.pumpWidget(
        await _app(
          env,
          Scaffold(
            body: ExpiringList(items: views.cast(), today: today),
          ),
        ),
      );
      expect(find.text('Expired (1)'), findsOneWidget);
      expect(find.text('Next 3 days (1)'), findsOneWidget);
      expect(find.text('This week (1)'), findsOneWidget);
      expect(find.textContaining('Old milk'), findsOneWidget);
      expect(find.text('Expired 2 d ago'), findsOneWidget);
      expect(find.text('In 2 d'), findsOneWidget);
      expect(find.text('In 6 d'), findsOneWidget);
      expect(find.textContaining('Wine'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => env.close());
    });
  });

  group('manual / keyboard-wedge input', () {
    testWidgets('typed code + Enter is reported and the field cleared', (
      tester,
    ) async {
      final codes = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CodeScanner(onCode: codes.add, forceManual: true),
          ),
        ),
      );
      await tester.enterText(
        find.byKey(const Key('manualCodeField')),
        ' 4012345678901 ',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(codes, ['4012345678901']);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('manualCodeField')))
            .controller!
            .text,
        '',
      );
    });
  });

  group('label pdf', () {
    test('builds a multi-page A4 sheet', () async {
      final labels = [
        for (var i = 0; i < 25; i++)
          LabelData(
            name: 'Shelf $i',
            path: 'Kitchen › Shelf $i',
            code: 'INVLOC:ABC${i.toString().padLeft(3, '0')}',
          ),
      ];
      final bytes = await buildLabelsPdf(labels);
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
      expect(bytes.length, greaterThan(1000));
    });

    test('renders umlauts and non-Latin text with the bundled font', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final warnings = <String>[];
      final bytes = await runZoned(
        () => buildLabelsPdf(const [
          LabelData(
            name: 'Vorratsschrank Ärger Ωmega 食品',
            path: 'Küche › Vorratsschrank',
            code: 'INVLOC:KUE123',
          ),
        ]),
        zoneSpecification: ZoneSpecification(
          print: (self, parent, zone, line) => warnings.add(line),
        ),
      );
      expect(
        warnings.where((w) => w.toLowerCase().contains('unicode')),
        isEmpty,
        reason: warnings.join('\n'),
      );
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
      // The font is embedded (subset name carries the family).
      expect(latin1.decode(bytes, allowInvalid: true), contains('DejaVuSans'));
    });
  });

  group('font license', () {
    testWidgets('DejaVu license is in the LicenseRegistry', (tester) async {
      registerFontLicenses();
      final entries = await LicenseRegistry.licenses.toList();
      final dejavu = entries.where(
        (e) => e.packages.contains('DejaVu Sans (font)'),
      );
      expect(dejavu, hasLength(1));
      expect(
        dejavu.single.paragraphs.map((p) => p.text).join(' '),
        contains('Bitstream Vera'),
      );
    });
  });

  group('app version', () {
    test('comes from the platform package info', () async {
      PackageInfo.setMockInitialValues(
        appName: 'Home Inventory',
        packageName: 'x',
        version: '3.4.5',
        buildNumber: '7',
        buildSignature: '',
      );
      final c = ProviderContainer();
      addTearDown(c.dispose);
      expect(await c.read(appVersionProvider.future), '3.4.5');
    });
  });
}
