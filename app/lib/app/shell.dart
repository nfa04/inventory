// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'adaptive_scaffold.dart';

const appDestinations = [
  AppDestination('Inventory', Icons.inventory_2_outlined, Icons.inventory_2),
  AppDestination('Expiring', Icons.schedule_outlined, Icons.schedule),
  AppDestination('Scan', Icons.qr_code_scanner_outlined, Icons.qr_code_scanner),
  AppDestination('Locations', Icons.account_tree_outlined, Icons.account_tree),
  AppDestination('Settings', Icons.settings_outlined, Icons.settings),
];

/// Wraps the five tab branches in the adaptive navigation scaffold.
class AppShell extends StatelessWidget {
  const AppShell({super.key, required this.navigationShell});
  final StatefulNavigationShell navigationShell;

  @override
  Widget build(BuildContext context) {
    final index = navigationShell.currentIndex;
    return AdaptiveScaffold(
      destinations: appDestinations,
      selectedIndex: index,
      onSelected: (i) =>
          navigationShell.goBranch(i, initialLocation: i == index),
      railLeading: const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: Icon(Icons.kitchen, size: 32),
      ),
      body: navigationShell,
    );
  }
}
