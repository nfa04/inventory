// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/providers.dart';
import 'router.dart';

/// Entry point. Structure:
///  - lib/core/providers.dart  riverpod wiring (db, api, repos, sync, auth)
///  - lib/router.dart          go_router routes + auth redirect
///  - lib/features/...         screens (placeholders for now)
/// The UI talks ONLY to the repositories in lib/data/repos/ (via providers).
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProviderScope(child: InventoryApp()));
}

const _seed = Color(0xFF2E7D32); // green

ThemeData _theme(Brightness b) => ThemeData(
  useMaterial3: true,
  colorScheme: ColorScheme.fromSeed(seedColor: _seed, brightness: b),
);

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
    return MaterialApp.router(
      title: 'Home Inventory',
      theme: _theme(Brightness.light),
      darkTheme: _theme(Brightness.dark),
      themeMode: ThemeMode.system,
      routerConfig: ref.watch(routerProvider),
    );
  }
}
