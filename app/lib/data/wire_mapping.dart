// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:drift/drift.dart';

import '../core/wire.dart';
import 'db/database.dart';

/// Row -> push payload (`data` field of an op). `rev` is never sent.
Map<String, dynamic> locationToWire(Location l) => {
  'id': l.id,
  'parent_id': l.parentId,
  'name': l.name,
  'code': l.code,
  'sort': l.sort,
  'updated_at': fmtTs(l.updatedAt),
  'deleted_at': l.deletedAt == null ? null : fmtTs(l.deletedAt!),
};

Map<String, dynamic> productToWire(Product p) => {
  'id': p.id,
  'barcode': p.barcode,
  'name': p.name,
  'brand': p.brand,
  'image_url': p.imageUrl,
  'default_unit': p.defaultUnit,
  'source': p.source,
  'updated_at': fmtTs(p.updatedAt),
  'deleted_at': p.deletedAt == null ? null : fmtTs(p.deletedAt!),
};

Map<String, dynamic> itemToWire(Item i) => {
  'id': i.id,
  'product_id': i.productId,
  'location_id': i.locationId,
  // Ignored by the server on upsert (quantity only changes via adjustments).
  'quantity': i.quantity,
  'unit': i.unit,
  'expires_on': i.expiresOn,
  'note': i.note,
  'updated_at': fmtTs(i.updatedAt),
  'deleted_at': i.deletedAt == null ? null : fmtTs(i.deletedAt!),
};

Map<String, dynamic> adjustmentToWire(Adjustment a) => {
  'id': a.id,
  'item_id': a.itemId,
  'delta': a.delta,
  'at': fmtTs(a.at),
};

Map<String, dynamic> deleteWire(String id, DateTime updatedAt) => {
  'id': id,
  'updated_at': fmtTs(updatedAt),
};

// ---- wire -> companions (pull) ----

LocationsCompanion locationFromWire(Map<String, dynamic> j) =>
    LocationsCompanion.insert(
      id: j['id'] as String,
      parentId: Value(j['parent_id'] as String?),
      name: j['name'] as String,
      code: Value(j['code'] as String?),
      sort: Value((j['sort'] as num?)?.toInt() ?? 0),
      updatedAt: parseTs(j['updated_at'] as String),
      deletedAt: Value(parseTsOrNull(j['deleted_at'])),
      rev: Value((j['rev'] as num?)?.toInt() ?? 0),
    );

ProductsCompanion productFromWire(Map<String, dynamic> j) =>
    ProductsCompanion.insert(
      id: j['id'] as String,
      barcode: Value(j['barcode'] as String?),
      name: j['name'] as String,
      brand: Value(j['brand'] as String?),
      imageUrl: Value(j['image_url'] as String?),
      defaultUnit: Value((j['default_unit'] as String?) ?? 'pcs'),
      source: Value((j['source'] as String?) ?? 'manual'),
      mergedInto: Value(j['merged_into'] as String?),
      updatedAt: parseTs(j['updated_at'] as String),
      deletedAt: Value(parseTsOrNull(j['deleted_at'])),
      rev: Value((j['rev'] as num?)?.toInt() ?? 0),
    );

ItemsCompanion itemFromWire(Map<String, dynamic> j, {double quantityAdd = 0}) =>
    ItemsCompanion.insert(
      id: j['id'] as String,
      productId: j['product_id'] as String,
      locationId: j['location_id'] as String,
      quantity: Value(((j['quantity'] as num?) ?? 0).toDouble() + quantityAdd),
      unit: Value((j['unit'] as String?) ?? 'pcs'),
      expiresOn: Value(j['expires_on'] as String?),
      note: Value(j['note'] as String?),
      addedBy: Value(j['added_by'] as String?),
      updatedAt: parseTs(j['updated_at'] as String),
      deletedAt: Value(parseTsOrNull(j['deleted_at'])),
      rev: Value((j['rev'] as num?)?.toInt() ?? 0),
    );

AdjustmentsCompanion adjustmentFromWire(Map<String, dynamic> j) =>
    AdjustmentsCompanion.insert(
      id: j['id'] as String,
      itemId: j['item_id'] as String,
      delta: (j['delta'] as num).toDouble(),
      userId: Value(j['user_id'] as String?),
      at: parseTs(j['at'] as String),
      rev: Value((j['rev'] as num?)?.toInt() ?? 0),
    );

UsersCompanion userFromWire(Map<String, dynamic> j) => UsersCompanion.insert(
  id: j['id'] as String,
  username: j['username'] as String,
  role: Value((j['role'] as String?) ?? 'member'),
  disabled: Value((j['disabled'] as bool?) ?? false),
);
