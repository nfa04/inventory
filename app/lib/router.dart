// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'app/shell.dart';
import 'core/providers.dart';
import 'features/auth/login_screen.dart';
import 'features/inventory/expiring_screen.dart';
import 'features/inventory/inventory_screen.dart';
import 'features/inventory/item_detail_screen.dart';
import 'features/locations/label_print_screen.dart';
import 'features/locations/location_detail_screen.dart';
import 'features/locations/locations_screen.dart';
import 'features/scan/scan_screen.dart';
import 'features/settings/settings_screen.dart';
import 'features/settings/sync_issues_screen.dart';
import 'features/settings/users_screen.dart';

/// App routes. Auth guard: until [AuthController.init] has read secure
/// storage we show `/splash`; then logged-out users are redirected to
/// `/login` and logged-in users away from it.
final routerProvider = Provider<GoRouter>((ref) {
  final refresh = ValueNotifier<int>(0);
  ref.listen(authControllerProvider, (_, _) => refresh.value++);
  ref.onDispose(refresh.dispose);

  return GoRouter(
    initialLocation: '/inventory',
    refreshListenable: refresh,
    redirect: (context, state) {
      final auth = ref.read(authControllerProvider);
      final atSplash = state.matchedLocation == '/splash';
      if (!auth.loaded) return atSplash ? null : '/splash';
      final atLogin = state.matchedLocation == '/login';
      if (!auth.isLoggedIn) return atLogin ? null : '/login';
      if (atLogin || atSplash || state.matchedLocation == '/') {
        return '/inventory';
      }
      return null;
    },
    routes: [
      GoRoute(
        path: '/splash',
        builder: (_, _) =>
            const Scaffold(body: Center(child: CircularProgressIndicator())),
      ),
      GoRoute(path: '/login', builder: (_, _) => const LoginScreen()),
      StatefulShellRoute.indexedStack(
        builder: (_, _, shell) => AppShell(navigationShell: shell),
        branches: [
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/inventory',
                builder: (_, _) => const InventoryScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/expiring',
                builder: (_, _) => const ExpiringScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(path: '/scan', builder: (_, _) => const ScanScreen()),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/locations',
                builder: (_, _) => const LocationsScreen(),
                routes: [
                  GoRoute(
                    path: ':id',
                    builder: (_, s) => LocationDetailScreen(
                      key: ValueKey(s.pathParameters['id']),
                      locationId: s.pathParameters['id']!,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
      GoRoute(
        path: '/item/:id',
        builder: (_, s) => ItemDetailScreen(itemId: s.pathParameters['id']!),
      ),
      GoRoute(path: '/settings', builder: (_, _) => const SettingsScreen()),
      GoRoute(path: '/labels', builder: (_, _) => const LabelPrintScreen()),
      GoRoute(path: '/users', builder: (_, _) => const UsersScreen()),
      GoRoute(
        path: '/sync-issues',
        builder: (_, _) => const SyncIssuesScreen(),
      ),
    ],
  );
});
