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

/// Rebuilds with whether the rail is fully extended. The rail does not rebuild
/// its header and footer itself when the window is resized.
class _RailExtended extends StatelessWidget {
  const _RailExtended({required this.builder});
  final Widget Function(BuildContext context, bool extended) builder;

  @override
  Widget build(BuildContext context) {
    final animation = NavigationRail.extendedAnimation(context);
    return ListenableBuilder(
      listenable: animation,
      builder: (context, _) => builder(context, animation.value == 1),
    );
  }
}

/// A rail row whose icon and label line up with the destinations.
class _RailRow extends StatelessWidget {
  const _RailRow({required this.icon, required this.label});
  final Widget icon;
  final Widget label;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 48,
    child: Row(
      children: [
        // Matches the rail's collapsed width, less this row's side padding.
        SizedBox(width: 68, child: Center(child: icon)),
        const SizedBox(width: 6),
        Expanded(child: label),
      ],
    ),
  );
}

class _RailHeader extends StatelessWidget {
  const _RailHeader();
  @override
  Widget build(BuildContext context) => _RailExtended(builder: _build);

  Widget _build(BuildContext context, bool extended) {
    final cs = Theme.of(context).colorScheme;
    if (!extended) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Icon(Icons.kitchen, size: 32, color: cs.primary),
      );
    }
    return SizedBox(
      width: kRailExtendedWidth,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 8, 6, 8),
        child: _RailRow(
          icon: Icon(Icons.kitchen, size: 28, color: cs.primary),
          label: Text(
            'Home Inventory',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleSmall,
          ),
        ),
      ),
    );
  }
}

class _RailSettings extends StatelessWidget {
  const _RailSettings();
  @override
  Widget build(BuildContext context) => _RailExtended(builder: _build);

  Widget _build(BuildContext context, bool extended) {
    const key = Key('settingsButton');
    void open() => context.push('/settings');
    if (!extended) {
      return IconButton(
        key: key,
        tooltip: 'Settings',
        icon: const Icon(Icons.settings_outlined),
        onPressed: open,
      );
    }
    final cs = Theme.of(context).colorScheme;
    return SizedBox(
      width: kRailExtendedWidth,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: key,
            customBorder: const StadiumBorder(),
            onTap: open,
            child: _RailRow(
              icon: Icon(Icons.settings_outlined, color: cs.onSurfaceVariant),
              label: Text(
                'Settings',
                style: Theme.of(context).textTheme.labelLarge
                    ?.copyWith(color: cs.onSurfaceVariant),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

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
      railLeading: const _RailHeader(),
      railTrailing: const _RailSettings(),
      // Own messenger: messages appear inside the tab, above its buttons.
      body: ScaffoldMessenger(child: navigationShell),
    );
  }
}
