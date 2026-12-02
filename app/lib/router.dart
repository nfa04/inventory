// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'core/providers.dart';
import 'features/placeholder/placeholder_screens.dart';

/// App routes. Auth guard: until [AuthController.init] has read secure
/// storage we show `/splash`; then logged-out users are redirected to
/// `/login` and logged-in users away from it.
///
/// UI work: replace the builders (and add routes) here.
final routerProvider = Provider<GoRouter>((ref) {
  final refresh = ValueNotifier<int>(0);
  ref.listen(authControllerProvider, (_, _) => refresh.value++);
  ref.onDispose(refresh.dispose);

  return GoRouter(
    initialLocation: '/',
    refreshListenable: refresh,
    redirect: (context, state) {
      final auth = ref.read(authControllerProvider);
      final atSplash = state.matchedLocation == '/splash';
      if (!auth.loaded) return atSplash ? null : '/splash';
      final atLogin = state.matchedLocation == '/login';
      if (!auth.isLoggedIn) return atLogin ? null : '/login';
      if (atLogin || atSplash) return '/';
      return null;
    },
    routes: [
      GoRoute(
        path: '/splash',
        builder: (_, _) =>
            const Scaffold(body: Center(child: CircularProgressIndicator())),
      ),
      GoRoute(path: '/', builder: (_, _) => const HomePlaceholder()),
      GoRoute(path: '/login', builder: (_, _) => const LoginPlaceholder()),
    ],
  );
});
