// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:dio/dio.dart';

import 'models.dart';

/// Error from the server (contract error JSON) or the transport.
///
/// [code] is one of the contract codes (`unauthorized`, `forbidden`,
/// `not_found`, `validation`, `conflict`, `internal`) or the client-side
/// pseudo codes `network` (no connection / timeout) and `unknown`.
class ApiException implements Exception {
  const ApiException(this.code, this.message, {this.statusCode});
  final String code;
  final String message;
  final int? statusCode;

  bool get isNetwork => code == 'network';
  bool get isUnauthorized => code == 'unauthorized';

  @override
  String toString() => 'ApiException($code, $message)';
}

/// The slice of the API the sync engine needs (lets tests fake it easily).
abstract class SyncApi {
  Future<List<PushResult>> push(List<PushOp> ops);
  Future<PullResponse> pull({required int since, int limit = 500});
}

/// Typed dio wrapper around the server API (see docs/CONTRACT.md).
class ApiClient implements SyncApi {
  ApiClient({
    String baseUrl = '',
    this.tokenProvider,
    this.onUnauthorized,
    Dio? dio,
  }) : _dio = dio ?? Dio() {
    this.baseUrl = baseUrl;
    _dio.options
      ..connectTimeout = const Duration(seconds: 10)
      ..receiveTimeout = const Duration(seconds: 30)
      ..headers['Accept'] = 'application/json';
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (o, h) {
          final t = tokenProvider?.call();
          if (t != null && !o.extra.containsKey('noAuth')) {
            o.headers['Authorization'] = 'Bearer $t';
          }
          h.next(o);
        },
      ),
    );
  }

  final Dio _dio;
  final String? Function()? tokenProvider;

  /// Called when an authenticated request comes back 401 (token revoked).
  void Function()? onUnauthorized;

  String get baseUrl => _dio.options.baseUrl;
  set baseUrl(String v) => _dio.options.baseUrl = v;

  Future<T> _call<T>(
    Future<Response<dynamic>> Function() req,
    T Function(dynamic body) parse, {
    bool auth = true,
  }) async {
    try {
      final r = await req();
      return parse(r.data);
    } on DioException catch (e) {
      final ex = _mapError(e);
      if (auth && ex.isUnauthorized) onUnauthorized?.call();
      throw ex;
    }
  }

  static ApiException _mapError(DioException e) {
    final res = e.response;
    if (res == null) {
      return ApiException('network', e.message ?? 'Network error');
    }
    final data = res.data;
    if (data is Map && data['error'] is Map) {
      final err = data['error'] as Map;
      return ApiException(
        (err['code'] as String?) ?? 'unknown',
        (err['message'] as String?) ?? 'Request failed',
        statusCode: res.statusCode,
      );
    }
    final code = switch (res.statusCode) {
      401 => 'unauthorized',
      403 => 'forbidden',
      404 => 'not_found',
      400 || 422 => 'validation',
      409 => 'conflict',
      _ => 'internal',
    };
    return ApiException(
      code,
      'HTTP ${res.statusCode}',
      statusCode: res.statusCode,
    );
  }

  static Map<String, dynamic> _map(dynamic b) => b as Map<String, dynamic>;

  // ---- auth ----
  Future<LoginResult> login(String username, String password) => _call(
    () => _dio.post(
      '/api/auth/login',
      data: {'username': username, 'password': password},
      options: Options(extra: {'noAuth': true}),
    ),
    (b) {
      final m = _map(b);
      return LoginResult(
        token: m['token'] as String,
        user: ApiUser.fromJson(_map(m['user'])),
        householdId: m['household_id'] as String,
      );
    },
    auth: false,
  );

  Future<void> logout() =>
      _call(() => _dio.post('/api/auth/logout'), (_) {}, auth: false);

  Future<MeResult> me() => _call(() => _dio.get('/api/me'), (b) {
    final m = _map(b);
    return MeResult(
      user: ApiUser.fromJson(_map(m['user'])),
      householdId: m['household_id'] as String,
    );
  });

  // ---- users ----
  Future<List<ApiUser>> listUsers() => _call(
    () => _dio.get('/api/users'),
    (b) => (b as List)
        .map((e) => ApiUser.fromJson(e as Map<String, dynamic>))
        .toList(),
  );

  Future<ApiUser> createUser({
    required String username,
    required String password,
    required String role,
  }) => _call(
    () => _dio.post(
      '/api/users',
      data: {'username': username, 'password': password, 'role': role},
    ),
    (b) => ApiUser.fromJson(_map(b)),
  );

  Future<ApiUser> updateUser(
    String id, {
    String? password,
    String? role,
    bool? disabled,
  }) => _call(
    () => _dio.patch(
      '/api/users/$id',
      data: {'password': ?password, 'role': ?role, 'disabled': ?disabled},
    ),
    (b) => ApiUser.fromJson(_map(b)),
  );

  // ---- about / lookup ----
  Future<AboutInfo> about() => _call(
    () => _dio.get('/api/about', options: Options(extra: {'noAuth': true})),
    (b) => AboutInfo.fromJson(_map(b)),
    auth: false,
  );

  /// Returns null when the server has no data for [barcode]. Never creates.
  Future<ProductLookupData?> productLookup(String barcode) => _call(
    () => _dio.get('/api/products/lookup/${Uri.encodeComponent(barcode)}'),
    (b) {
      final m = _map(b);
      if (m['found'] != true) return null;
      return ProductLookupData.fromJson(
        _map(m['product']),
        (m['source'] as String?) ?? 'off',
      );
    },
  );

  // ---- sync ----
  @override
  Future<List<PushResult>> push(List<PushOp> ops) => _call(
    () => _dio.post(
      '/api/sync/push',
      data: {'ops': ops.map((o) => o.toJson()).toList()},
    ),
    (b) => (_map(b)['results'] as List)
        .map((e) => PushResult.fromJson(e as Map<String, dynamic>))
        .toList(),
  );

  @override
  Future<PullResponse> pull({required int since, int limit = 500}) => _call(
    () => _dio.get(
      '/api/sync/pull',
      queryParameters: {'since': since, 'limit': limit},
    ),
    (b) => PullResponse.fromJson(_map(b)),
  );
}
