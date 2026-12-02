// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Minimal key/value abstraction so [AuthStore] can be tested without a
/// platform channel.
abstract class KeyValueStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class SecureKeyValueStore implements KeyValueStore {
  SecureKeyValueStore([FlutterSecureStorage? s])
    : _s = s ?? const FlutterSecureStorage();
  final FlutterSecureStorage _s;

  @override
  Future<String?> read(String key) => _s.read(key: key);
  @override
  Future<void> write(String key, String value) =>
      _s.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _s.delete(key: key);
}

class MemoryKeyValueStore implements KeyValueStore {
  final Map<String, String> data = {};
  @override
  Future<String?> read(String key) async => data[key];
  @override
  Future<void> write(String key, String value) async => data[key] = value;
  @override
  Future<void> delete(String key) async => data.remove(key);
}

/// The signed-in user as stored locally.
class StoredUser {
  const StoredUser({
    required this.id,
    required this.username,
    required this.role,
    this.householdId,
  });
  final String id;
  final String username;
  final String role;
  final String? householdId;

  bool get isAdmin => role == 'admin';

  Map<String, dynamic> toJson() => {
    'id': id,
    'username': username,
    'role': role,
    'household_id': householdId,
  };

  factory StoredUser.fromJson(Map<String, dynamic> j) => StoredUser(
    id: j['id'] as String,
    username: j['username'] as String,
    role: j['role'] as String,
    householdId: j['household_id'] as String?,
  );
}

/// Token, server URL and current user, persisted in secure storage. Values
/// are cached in memory after [load] so reads are synchronous.
class AuthStore {
  AuthStore(this._kv);
  final KeyValueStore _kv;

  static const _kToken = 'auth_token';
  static const _kUrl = 'server_url';
  static const _kUser = 'current_user';

  String? _token;
  String? _serverUrl;
  StoredUser? _user;

  String? get token => _token;
  String? get serverUrl => _serverUrl;
  StoredUser? get user => _user;
  bool get isLoggedIn => _token != null && _user != null;

  Future<void> load() async {
    _token = await _kv.read(_kToken);
    _serverUrl = await _kv.read(_kUrl);
    final u = await _kv.read(_kUser);
    _user = u == null
        ? null
        : StoredUser.fromJson(jsonDecode(u) as Map<String, dynamic>);
  }

  Future<void> setServerUrl(String url) async {
    _serverUrl = normalizeServerUrl(url);
    await _kv.write(_kUrl, _serverUrl!);
  }

  Future<void> saveSession({
    required String token,
    required StoredUser user,
  }) async {
    _token = token;
    _user = user;
    await _kv.write(_kToken, token);
    await _kv.write(_kUser, jsonEncode(user.toJson()));
  }

  /// Forgets token and user but keeps the server URL.
  Future<void> clearSession() async {
    _token = null;
    _user = null;
    await _kv.delete(_kToken);
    await _kv.delete(_kUser);
  }

  /// Trims whitespace and trailing slashes, adds `https://` if no scheme.
  static String normalizeServerUrl(String url) {
    var u = url.trim();
    if (u.isEmpty) return u;
    if (!u.contains('://')) u = 'https://$u';
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }
}
