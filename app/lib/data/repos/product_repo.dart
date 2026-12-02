// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:drift/drift.dart';

import '../../core/api_client.dart';
import '../../core/ids.dart';
import '../../core/models.dart';
import '../db/database.dart';
import '../wire_mapping.dart';
import 'repo_support.dart';

/// Result of [ProductRepo.resolveBarcode]. Exactly one of [local] / [lookup]
/// is non-null. Nothing has been created.
class BarcodeResolution {
  const BarcodeResolution.local(Product this.local) : lookup = null;
  const BarcodeResolution.remote(ProductLookupData this.lookup) : local = null;
  final Product? local;
  final ProductLookupData? lookup;
  bool get isKnownLocally => local != null;
}

class ProductRepo {
  ProductRepo(this._c, this._api);
  final RepoContext _c;
  final ApiClient? _api;
  AppDatabase get _db => _c.db;

  Future<Product?> getById(String id) => (_db.select(
    _db.products,
  )..where((p) => p.id.equals(id))).getSingleOrNull();

  /// Non-deleted, non-merged product with this barcode, or null.
  Future<Product?> findByBarcode(String barcode) =>
      (_db.select(_db.products)
            ..where(
              (p) =>
                  p.barcode.equals(barcode.trim()) &
                  p.deletedAt.isNull() &
                  p.mergedInto.isNull(),
            )
            ..limit(1))
          .getSingleOrNull();

  /// local -> server lookup (if reachable) -> null. Never creates anything;
  /// network errors yield null.
  Future<BarcodeResolution?> resolveBarcode(String barcode) async {
    final b = barcode.trim();
    final local = await findByBarcode(b);
    if (local != null) return BarcodeResolution.local(local);
    final api = _api;
    if (api == null) return null;
    try {
      final r = await api.productLookup(b);
      return r == null ? null : BarcodeResolution.remote(r);
    } on ApiException {
      return null;
    }
  }

  /// Creates a product. If a non-deleted product with the same [barcode]
  /// already exists locally it is returned instead (no duplicate).
  Future<Product> create({
    required String name,
    String? barcode,
    String? brand,
    String? imageUrl,
    String defaultUnit = 'pcs',
    String source = 'manual',
  }) async {
    final n = name.trim();
    if (n.isEmpty) {
      throw const RepoException('validation', 'Name must not be empty');
    }
    final bc = (barcode == null || barcode.trim().isEmpty)
        ? null
        : barcode.trim();
    return _c.write(() async {
      if (bc != null) {
        final existing = await findByBarcode(bc);
        if (existing != null) return existing;
      }
      final p = Product(
        id: newId(),
        barcode: bc,
        name: n,
        brand: brand,
        imageUrl: imageUrl,
        defaultUnit: defaultUnit,
        source: source,
        mergedInto: null,
        updatedAt: _c.now(),
        deletedAt: null,
        rev: 0,
      );
      await _db.into(_db.products).insert(p);
      await _c.enqueue('product', 'upsert', p.id, productToWire(p));
      return p;
    });
  }

  /// Creates a product from server lookup data.
  Future<Product> createFromLookup(ProductLookupData d) => create(
    name: d.name,
    barcode: d.barcode,
    brand: d.brand,
    imageUrl: d.imageUrl,
    defaultUnit: d.defaultUnit,
    source: d.source == 'off' ? 'off' : 'manual',
  );

  /// Updates the given fields (null = unchanged; use [clearBrand] /
  /// [clearImageUrl] to blank them).
  Future<Product> update(
    String id, {
    String? name,
    String? barcode,
    String? brand,
    String? imageUrl,
    String? defaultUnit,
    bool clearBrand = false,
    bool clearImageUrl = false,
  }) {
    return _c.write(() async {
      final cur = await getById(id);
      if (cur == null || cur.deletedAt != null) {
        throw const RepoException('not_found', 'Product not found');
      }
      if (name != null && name.trim().isEmpty) {
        throw const RepoException('validation', 'Name must not be empty');
      }
      final next = cur.copyWith(
        name: name?.trim(),
        barcode: barcode == null
            ? const Value.absent()
            : Value(barcode.trim().isEmpty ? null : barcode.trim()),
        brand: clearBrand ? const Value(null) : Value.absentIfNull(brand),
        imageUrl: clearImageUrl
            ? const Value(null)
            : Value.absentIfNull(imageUrl),
        defaultUnit: defaultUnit,
        updatedAt: _c.now(),
      );
      await _db.update(_db.products).replace(next);
      await _c.enqueue('product', 'upsert', id, productToWire(next));
      return next;
    });
  }

  /// All non-deleted, non-merged products, optionally filtered by [search]
  /// (name / brand / barcode substring).
  Stream<List<Product>> watchAll({String? search}) {
    final q = search?.trim().toLowerCase();
    return (_db.select(_db.products)
          ..where((p) => p.deletedAt.isNull() & p.mergedInto.isNull())
          ..orderBy([(p) => OrderingTerm.asc(p.name)]))
        .watch()
        .map(
          (l) => q == null || q.isEmpty
              ? l
              : l
                    .where(
                      (p) =>
                          p.name.toLowerCase().contains(q) ||
                          (p.brand ?? '').toLowerCase().contains(q) ||
                          (p.barcode ?? '').contains(q),
                    )
                    .toList(),
        );
  }
}
