// SPDX-License-Identifier: AGPL-3.0-or-later

/// Public view of a user (wire format).
class ApiUser {
  const ApiUser({
    required this.id,
    required this.username,
    required this.role,
    this.disabled = false,
  });
  final String id;
  final String username;
  final String role;
  final bool disabled;

  factory ApiUser.fromJson(Map<String, dynamic> j) => ApiUser(
    id: j['id'] as String,
    username: j['username'] as String,
    role: j['role'] as String,
    disabled: (j['disabled'] as bool?) ?? false,
  );
}

class LoginResult {
  const LoginResult({
    required this.token,
    required this.user,
    required this.householdId,
  });
  final String token;
  final ApiUser user;
  final String householdId;
}

class MeResult {
  const MeResult({required this.user, required this.householdId});
  final ApiUser user;
  final String householdId;
}

class AboutInfo {
  const AboutInfo({
    required this.name,
    required this.version,
    required this.license,
    required this.sourceUrl,
  });
  final String name;
  final String version;
  final String license;
  final String? sourceUrl;

  factory AboutInfo.fromJson(Map<String, dynamic> j) => AboutInfo(
    name: j['name'] as String? ?? 'home-inventory',
    version: j['version'] as String? ?? '',
    license: j['license'] as String? ?? 'AGPL-3.0-or-later',
    sourceUrl: j['source_url'] as String?,
  );
}

/// Data returned by `GET /api/products/lookup/{barcode}` (never a created row).
class ProductLookupData {
  const ProductLookupData({
    required this.barcode,
    required this.name,
    this.brand,
    this.imageUrl,
    this.defaultUnit = 'pcs',
    this.source = 'off',
  });
  final String barcode;
  final String name;
  final String? brand;
  final String? imageUrl;
  final String defaultUnit;

  /// `household` or `off`.
  final String source;

  factory ProductLookupData.fromJson(Map<String, dynamic> p, String source) =>
      ProductLookupData(
        barcode: p['barcode'] as String,
        name: p['name'] as String,
        brand: p['brand'] as String?,
        imageUrl: p['image_url'] as String?,
        defaultUnit: (p['default_unit'] as String?) ?? 'pcs',
        source: source,
      );
}

class PushOp {
  const PushOp({
    required this.opId,
    required this.entity,
    required this.kind,
    required this.data,
  });
  final String opId;
  final String entity;
  final String kind;
  final Map<String, dynamic> data;

  Map<String, dynamic> toJson() => {
    'op_id': opId,
    'entity': entity,
    'kind': kind,
    'data': data,
  };
}

/// `ok`, `rejected` or `merged`.
class PushResult {
  const PushResult({
    required this.opId,
    required this.status,
    this.code,
    this.message,
    this.mergedInto,
  });
  final String opId;
  final String status;
  final String? code;
  final String? message;
  final String? mergedInto;

  factory PushResult.fromJson(Map<String, dynamic> j) => PushResult(
    opId: j['op_id'] as String,
    status: j['status'] as String,
    code: j['code'] as String?,
    message: j['message'] as String?,
    mergedInto: j['merged_into'] as String?,
  );
}

class PullResponse {
  const PullResponse({
    this.locations = const [],
    this.products = const [],
    this.items = const [],
    this.adjustments = const [],
    this.users = const [],
    required this.nextSince,
    required this.hasMore,
  });
  final List<Map<String, dynamic>> locations;
  final List<Map<String, dynamic>> products;
  final List<Map<String, dynamic>> items;
  final List<Map<String, dynamic>> adjustments;
  final List<Map<String, dynamic>> users;
  final int nextSince;
  final bool hasMore;

  static List<Map<String, dynamic>> _list(Object? o) =>
      ((o as List?) ?? const []).cast<Map<String, dynamic>>();

  factory PullResponse.fromJson(Map<String, dynamic> j) => PullResponse(
    locations: _list(j['locations']),
    products: _list(j['products']),
    items: _list(j['items']),
    adjustments: _list(j['adjustments']),
    users: _list(j['users']),
    nextSince: (j['next_since'] as num).toInt(),
    hasMore: (j['has_more'] as bool?) ?? false,
  );
}
