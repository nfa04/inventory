// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';

/// Material 3 window size classes.
enum WindowSize { compact, medium, expanded }

WindowSize windowSizeFor(double width) {
  if (width < 600) return WindowSize.compact;
  if (width < 840) return WindowSize.medium;
  return WindowSize.expanded;
}

class AppDestination {
  const AppDestination(
    this.label,
    this.icon,
    this.selectedIcon, {
    this.badge = 0,
  });
  final String label;
  final IconData icon;
  final IconData selectedIcon;

  /// Count shown on the icon; hidden when 0.
  final int badge;

  Widget iconWidget({bool selected = false}) => Badge(
    isLabelVisible: badge > 0,
    label: Text('$badge'),
    child: Icon(selected ? selectedIcon : icon),
  );
}

/// Width of the navigation rail when it shows labels beside the icons.
const kRailExtendedWidth = 208.0;

/// Adaptive navigation: compact -> NavigationBar, medium -> NavigationRail,
/// expanded -> extended NavigationRail (wide screens), body beside it.
class AdaptiveScaffold extends StatelessWidget {
  const AdaptiveScaffold({
    super.key,
    required this.destinations,
    required this.selectedIndex,
    required this.onSelected,
    required this.body,
    this.railLeading,
    this.railTrailing,
    this.floatingActionButton,
  });

  final List<AppDestination> destinations;
  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final Widget body;
  final Widget? railLeading;
  final Widget? railTrailing;
  final Widget? floatingActionButton;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final size = windowSizeFor(c.maxWidth);
        if (size == WindowSize.compact) {
          return Scaffold(
            body: body,
            floatingActionButton: floatingActionButton,
            bottomNavigationBar: NavigationBar(
              selectedIndex: selectedIndex,
              onDestinationSelected: onSelected,
              destinations: [
                for (final d in destinations)
                  NavigationDestination(
                    icon: d.iconWidget(),
                    selectedIcon: d.iconWidget(selected: true),
                    label: d.label,
                  ),
              ],
            ),
          );
        }
        final extended = c.maxWidth >= 1200;
        final cs = Theme.of(context).colorScheme;
        final tt = Theme.of(context).textTheme;
        return Scaffold(
          body: Row(
            children: [
              NavigationRail(
                extended: extended,
                minExtendedWidth: kRailExtendedWidth,
                selectedLabelTextStyle: extended
                    ? tt.labelLarge?.copyWith(color: cs.onSurface)
                    : null,
                unselectedLabelTextStyle: extended
                    ? tt.labelLarge?.copyWith(color: cs.onSurfaceVariant)
                    : null,
                selectedIndex: selectedIndex,
                onDestinationSelected: onSelected,
                labelType: extended
                    ? NavigationRailLabelType.none
                    : NavigationRailLabelType.all,
                leading: railLeading,
                trailing: railTrailing == null
                    ? null
                    : Expanded(
                        child: Align(
                          alignment: Alignment.bottomCenter,
                          child: Padding(
                            padding: const EdgeInsets.only(bottom: 16),
                            child: railTrailing,
                          ),
                        ),
                      ),
                destinations: [
                  for (final d in destinations)
                    NavigationRailDestination(
                      icon: d.iconWidget(),
                      selectedIcon: d.iconWidget(selected: true),
                      label: Text(d.label),
                    ),
                ],
              ),
              Expanded(child: body),
            ],
          ),
          floatingActionButton: floatingActionButton,
        );
      },
    );
  }
}
