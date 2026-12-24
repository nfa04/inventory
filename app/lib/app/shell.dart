// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../features/inventory/inventory_providers.dart';
import 'adaptive_scaffold.dart';

List<AppDestination> appDestinations({int expiring = 0}) => [
  const AppDestination(
    'Inventory',
    Icons.inventory_2_outlined,
    Icons.inventory_2,
  ),
  AppDestination(
    'Expiring',
    Icons.schedule_outlined,
    Icons.schedule,
    badge: expiring,
  ),
  const AppDestination(
    'Scan',
    Icons.qr_code_scanner_outlined,
    Icons.qr_code_scanner,
  ),
  const AppDestination(
    'Locations',
    Icons.account_tree_outlined,
    Icons.account_tree,
  ),
];

/// Wraps the four tab branches in the adaptive navigation scaffold.
class AppShell extends ConsumerWidget {
  const AppShell({super.key, required this.navigationShell});
  final StatefulNavigationShell navigationShell;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final index = navigationShell.currentIndex;
    final expiring = ref.watch(expiringItemsProvider).value?.length ?? 0;
    return AdaptiveScaffold(
      destinations: appDestinations(expiring: expiring),
      selectedIndex: index,
      onSelected: (i) =>
          navigationShell.goBranch(i, initialLocation: i == index),
      railLeading: const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: Icon(Icons.kitchen, size: 32),
      ),
      railTrailing: IconButton(
        key: const Key('settingsButton'),
        tooltip: 'Settings',
        icon: const Icon(Icons.settings_outlined),
        onPressed: () => context.push('/settings'),
      ),
      // Own messenger: messages appear inside the tab, above its buttons.
      body: ScaffoldMessenger(child: navigationShell),
    );
  }
}
