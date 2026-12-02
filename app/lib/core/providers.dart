// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/db/connection.dart';
import '../data/db/database.dart';
import '../data/repos/item_repo.dart';
import '../data/repos/location_repo.dart';
import '../data/repos/product_repo.dart';
import '../data/repos/repo_support.dart';
import '../data/repos/sync_issues_repo.dart';
import '../data/sync/sync_engine.dart';
import 'api_client.dart';
import 'auth_store.dart';

/// Riverpod wiring. The UI should only use the repository providers, the
/// sync status provider and [authControllerProvider].

// ---------------------------------------------------------------- infra

final authStoreProvider = Provider<AuthStore>(
  (ref) => AuthStore(SecureKeyValueStore()),
);

final databaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase(openAppConnection());
  ref.onDispose(db.close);
  return db;
});

final apiClientProvider = Provider<ApiClient>((ref) {
  final store = ref.watch(authStoreProvider);
  final api = ApiClient(
    baseUrl: store.serverUrl ?? '',
    tokenProvider: () => store.token,
    onUnauthorized: () =>
        ref.read(authControllerProvider.notifier).sessionExpired(),
  );
  return api;
});

/// `true` when the device has some network connection.
final onlineStreamProvider = Provider<Stream<bool>>((ref) {
  return Connectivity().onConnectivityChanged
      .map((l) => !l.contains(ConnectivityResult.none) && l.isNotEmpty)
      .distinct();
});

final syncEngineProvider = Provider<SyncEngine>((ref) {
  final store = ref.watch(authStoreProvider);
  final engine = SyncEngine(
    db: ref.watch(databaseProvider),
    api: ref.watch(apiClientProvider),
    isLoggedIn: () => store.isLoggedIn,
    onlineChanges: ref.watch(onlineStreamProvider),
  );
  ref.onDispose(engine.dispose);
  return engine;
});

/// Sync indicator state (idle / syncing / offline / error, last sync, pending).
final syncStatusProvider = StreamProvider<SyncStatus>(
  (ref) => ref.watch(syncEngineProvider).status,
);

// ---------------------------------------------------------------- repos

final repoContextProvider = Provider<RepoContext>((ref) {
  final store = ref.watch(authStoreProvider);
  return RepoContext(
    db: ref.watch(databaseProvider),
    currentUserId: () => store.user?.id,
    pokeSync: () => ref.read(syncEngineProvider).poke(),
  );
});

final locationRepoProvider = Provider(
  (ref) => LocationRepo(ref.watch(repoContextProvider)),
);

final productRepoProvider = Provider(
  (ref) =>
      ProductRepo(ref.watch(repoContextProvider), ref.watch(apiClientProvider)),
);

final itemRepoProvider = Provider(
  (ref) => ItemRepo(ref.watch(repoContextProvider)),
);

final syncIssuesRepoProvider = Provider(
  (ref) => SyncIssuesRepo(ref.watch(databaseProvider)),
);

// ---------------------------------------------------------------- auth

class AuthState {
  const AuthState({this.loaded = false, this.user, this.serverUrl});

  /// False until [AuthController.init] has read secure storage.
  final bool loaded;
  final StoredUser? user;
  final String? serverUrl;
  bool get isLoggedIn => user != null;
}

class AuthController extends Notifier<AuthState> {
  @override
  AuthState build() => const AuthState();

  AuthStore get _store => ref.read(authStoreProvider);
  ApiClient get _api => ref.read(apiClientProvider);

  /// Loads the stored session and starts the sync engine. Call once at start.
  Future<void> init() async {
    await _store.load();
    var url = _store.serverUrl;
    // On web the app is served by the server itself: default to same origin.
    if ((url == null || url.isEmpty) && kIsWeb) {
      url = Uri.base.origin;
      await _store.setServerUrl(url);
    }
    _api.baseUrl = url ?? '';
    state = AuthState(loaded: true, user: _store.user, serverUrl: url);
    await ref.read(syncEngineProvider).start();
  }

  /// Throws [ApiException] on failure.
  Future<void> login(String serverUrl, String username, String password) async {
    await _store.setServerUrl(serverUrl);
    _api.baseUrl = _store.serverUrl!;
    final r = await _api.login(username, password);
    await _store.saveSession(
      token: r.token,
      user: StoredUser(
        id: r.user.id,
        username: r.user.username,
        role: r.user.role,
        householdId: r.householdId,
      ),
    );
    state = AuthState(
      loaded: true,
      user: _store.user,
      serverUrl: _store.serverUrl,
    );
    // ignore: unawaited_futures
    ref.read(syncEngineProvider).syncNow();
  }

  /// Revokes the token (best effort) and clears the session. With
  /// [wipeLocalData] the local database (including unsynced changes!) is
  /// cleared too; check `syncStatus.pendingCount` first.
  Future<void> logout({bool wipeLocalData = true}) async {
    try {
      await _api.logout();
    } on ApiException {
      // Offline or already revoked: still sign out locally.
    }
    await _store.clearSession();
    if (wipeLocalData) await ref.read(databaseProvider).wipe();
    state = AuthState(loaded: true, serverUrl: _store.serverUrl);
  }

  /// The server answered 401: forget the token but keep local data.
  Future<void> sessionExpired() async {
    if (!_store.isLoggedIn) return;
    await _store.clearSession();
    state = AuthState(loaded: true, serverUrl: _store.serverUrl);
  }
}

final authControllerProvider = NotifierProvider<AuthController, AuthState>(
  AuthController.new,
);
