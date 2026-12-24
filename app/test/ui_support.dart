// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:home_inventory/app/theme.dart';
import 'package:home_inventory/core/auth_store.dart';
import 'package:home_inventory/core/prefs.dart';
import 'package:home_inventory/core/providers.dart';
import 'package:home_inventory/data/sync/sync_engine.dart';
import 'package:home_inventory/router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support.dart';

class _SignedIn extends AuthController {
  @override
  AuthState build() => const AuthState(
    loaded: true,
    user: StoredUser(id: 'user-1', username: 'sam', role: 'admin'),
    serverUrl: 'https://inventory.example.org',
  );
}

/// The whole app (real router and screens) on an in-memory database.
class AppHarness {
  AppHarness(this.tester, this.env);
  final WidgetTester tester;
  final TestEnv env;

  ProviderContainer get container => ProviderScope.containerOf(
    tester.element(find.byType(MaterialApp)),
    listen: false,
  );

  static Future<AppHarness> start(
    WidgetTester tester, {
    Size size = const Size(400, 850),
    Future<void> Function(TestEnv)? seed,
    ThemeMode theme = ThemeMode.light,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final env = TestEnv();
    if (seed != null) await tester.runAsync(() => seed(env));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          databaseProvider.overrideWithValue(env.db),
          repoContextProvider.overrideWithValue(env.ctx),
          productRepoProvider.overrideWithValue(env.products),
          authControllerProvider.overrideWith(_SignedIn.new),
          syncStatusProvider.overrideWith(
            (ref) => Stream.value(const SyncStatus()),
          ),
        ],
        child: Consumer(
          builder: (_, ref, _) => MaterialApp.router(
            debugShowCheckedModeBanner: false,
            theme: buildTheme(Brightness.light),
            darkTheme: buildTheme(Brightness.dark),
            themeMode: theme,
            routerConfig: ref.watch(routerProvider),
          ),
        ),
      ),
    );
    final h = AppHarness(tester, env);
    await h.settle();
    return h;
  }

  /// Lets real database work finish, then runs animations.
  Future<void> settle() async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 250));
    }
  }

  Future<void> tap(Finder f) async {
    await tester.ensureVisible(f);
    await tester.pump();
    await tester.tap(f);
    await settle();
  }

  Future<void> type(Key key, String text) async {
    await tester.enterText(find.byKey(key), text);
    await settle();
  }

  Future<T> db<T>(Future<T> Function(TestEnv) f) async =>
      (await tester.runAsync(() => f(env))) as T;

  /// Unmount, then close the database.
  Future<void> stop() async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
    await tester.runAsync(env.close);
  }
}
