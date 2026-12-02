// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app/theme.dart';
import 'core/font_licenses.dart';
import 'core/prefs.dart';
import 'core/providers.dart';
import 'router.dart';

/// Entry point. Structure:
///  - lib/core/providers.dart  riverpod wiring (db, api, repos, sync, auth)
///  - lib/core/prefs.dart      UI preferences (shared_preferences)
///  - lib/router.dart          go_router routes + auth redirect
///  - lib/app/                 theme, adaptive navigation shell
///  - lib/features/...         screens
/// The UI talks ONLY to the repositories in lib/data/repos/ (via providers).
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerFontLicenses();
  final prefs = await SharedPreferences.getInstance();
  runApp(
    ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      child: const InventoryApp(),
    ),
  );
}

class InventoryApp extends ConsumerStatefulWidget {
  const InventoryApp({super.key});
  @override
  ConsumerState<InventoryApp> createState() => _InventoryAppState();
}

class _InventoryAppState extends ConsumerState<InventoryApp> {
  @override
  void initState() {
    super.initState();
    // Loads the stored session, then starts the sync engine.
    Future.microtask(() => ref.read(authControllerProvider.notifier).init());
  }

  @override
  Widget build(BuildContext context) {
    return DynamicColorBuilder(
      builder: (light, dark) => MaterialApp.router(
        title: 'Home Inventory',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Brightness.light, light?.harmonized()),
        darkTheme: buildTheme(Brightness.dark, dark?.harmonized()),
        themeMode: ref.watch(themeModeProvider),
        routerConfig: ref.watch(routerProvider),
      ),
    );
  }
}
