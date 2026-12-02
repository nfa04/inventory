// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:math' as math;

import 'package:drift/drift.dart';

import '../../core/ids.dart';
import '../../core/wire.dart';
import '../db/database.dart';
import '../wire_mapping.dart';
import 'location_repo.dart';
import 'repo_support.dart';

/// An item joined with its product and location path, ready for display.
class ItemView {
  const ItemView({
    required this.item,
    required this.product,
    required this.locationPath,
  });
  final Item item;
  final Product product;

  /// "Kitchen › Pantry › Shelf 2"
  final String locationPath;

  /// Quantity to display (never negative).
  double get quantity => math.max(0, item.quantity);
  bool get inStock => item.quantity > 0;

  DateTime? get expiresOn =>
      item.expiresOn == null ? null : DateTime.tryParse(item.expiresOn!);

  /// Whole days until expiry relative to [today] (negative = expired).
  int? daysUntilExpiry([DateTime? today]) {
    final e = expiresOn;
    if (e == null) return null;
    final t = today ?? DateTime.now();
    return DateTime(
      e.year,
      e.month,
      e.day,
    ).difference(DateTime(t.year, t.month, t.day)).inDays;
  }
}

/// One quantity change applied by an operation (used by undo).
class AppliedAdjustment {
  const AppliedAdjustment(this.itemId, this.delta);
  final String itemId;
  final double delta;
}

/// One location change applied by an operation (used by undo).
class AppliedRelocation {
  const AppliedRelocation(this.itemId, this.fromLocationId);
  final String itemId;
  final String fromLocationId;
}

/// Opaque handle returned by mutating item operations; pass to
/// [ItemRepo.undo] to revert it (inverse adjustments).
class UndoToken {
  const UndoToken({
    required this.itemId,
    this.adjustments = const [],
    this.relocations = const [],
    this.createdItem = false,
  });

  /// The (target) item the operation affected, e.g. for "+1 Tomatoes (3)".
  final String itemId;
  final List<AppliedAdjustment> adjustments;
  final List<AppliedRelocation> relocations;
  final bool createdItem;

  bool get isEmpty => adjustments.isEmpty && relocations.isEmpty;
}

class HistoryEntry {
  const HistoryEntry(this.adjustment, this.username);
  final Adjustment adjustment;
  final String? username;
}

class ItemRepo {
  ItemRepo(this._c);
  final RepoContext _c;
  AppDatabase get _db => _c.db;

  // ---------- reads ----------

  Future<Item?> getById(String id) =>
      (_db.select(_db.items)..where((i) => i.id.equals(id))).getSingleOrNull();

  Future<ItemView?> getView(String id) async {
    final it = await getById(id);
    if (it == null) return null;
    final v = await _views([it]);
    return v.isEmpty ? null : v.first;
  }

  Future<List<ItemView>> _views(List<Item> items) async {
    final products = {
      for (final p in await _db.select(_db.products).get()) p.id: p,
    };
    final locs = {
      for (final l in await _db.select(_db.locations).get()) l.id: l,
    };
    Product? resolve(String id) {
      var p = products[id];
      var guard = 0;
      while (p != null && p.mergedInto != null && guard++ < 8) {
        final n = products[p.mergedInto];
        if (n == null) break;
        p = n;
      }
      return p;
    }

    final out = <ItemView>[];
    for (final i in items) {
      final p = resolve(i.productId);
      if (p == null) continue;
      out.add(
        ItemView(
          item: i,
          product: p,
          locationPath: locationPathFromMap(locs, i.locationId),
        ),
      );
    }
    return out;
  }

  Set<String> _subtree(String rootId, List<Location> all) {
    final byParent = <String?, List<String>>{};
    for (final l in all) {
      (byParent[l.parentId] ??= []).add(l.id);
    }
    final out = <String>{};
    final stack = [rootId];
    while (stack.isNotEmpty) {
      final id = stack.removeLast();
      if (out.add(id)) stack.addAll(byParent[id] ?? const []);
    }
    return out;
  }

  Stream<List<ItemView>> _watchViews(Future<List<ItemView>> Function() load) {
    return _db
        .customSelect(
          'SELECT 1',
          readsFrom: {_db.items, _db.products, _db.locations},
        )
        .watch()
        .asyncMap((_) => load());
  }

  /// Non-deleted items, joined with product and location path, sorted by
  /// product name. [locationId] includes that location's descendants.
  /// [search] matches product name/brand/barcode, note and location path.
  Stream<List<ItemView>> watchItems({
    String? locationId,
    String? search,
    bool includeOutOfStock = false,
  }) {
    return _watchViews(() async {
      var rows = await (_db.select(
        _db.items,
      )..where((i) => i.deletedAt.isNull())).get();
      if (!includeOutOfStock) rows = rows.where((i) => i.quantity > 0).toList();
      if (locationId != null) {
        final ids = _subtree(locationId, await _db.select(_db.locations).get());
        rows = rows.where((i) => ids.contains(i.locationId)).toList();
      }
      var views = await _views(rows);
      final q = search?.trim().toLowerCase();
      if (q != null && q.isNotEmpty) {
        views = views.where((v) {
          return v.product.name.toLowerCase().contains(q) ||
              (v.product.brand ?? '').toLowerCase().contains(q) ||
              (v.product.barcode ?? '').contains(q) ||
              (v.item.note ?? '').toLowerCase().contains(q) ||
              v.locationPath.toLowerCase().contains(q);
        }).toList();
      }
      views.sort(
        (a, b) => a.product.name.toLowerCase().compareTo(
          b.product.name.toLowerCase(),
        ),
      );
      return views;
    });
  }

  /// In-stock items expiring within [days] days from today (already expired
  /// ones included), soonest first.
  Stream<List<ItemView>> watchExpiring(int days, {DateTime? today}) {
    return _watchViews(() async {
      final t = today ?? DateTime.now();
      final limit = fmtDate(DateTime(t.year, t.month, t.day + days));
      final rows =
          await (_db.select(_db.items)
                ..where(
                  (i) =>
                      i.deletedAt.isNull() &
                      i.quantity.isBiggerThanValue(0) &
                      i.expiresOn.isNotNull() &
                      i.expiresOn.isSmallerOrEqualValue(limit),
                )
                ..orderBy([(i) => OrderingTerm.asc(i.expiresOn)]))
              .get();
      return _views(rows);
    });
  }

  /// Adjustments of an item, newest first, with the user name.
  Future<List<HistoryEntry>> history(String itemId) async {
    final adj =
        await (_db.select(_db.adjustments)
              ..where((a) => a.itemId.equals(itemId))
              ..orderBy([(a) => OrderingTerm.desc(a.at)]))
            .get();
    final users = {
      for (final u in await _db.select(_db.users).get()) u.id: u.username,
    };
    return [for (final a in adj) HistoryEntry(a, users[a.userId])];
  }

  Stream<List<HistoryEntry>> watchHistory(String itemId) => _db
      .customSelect('SELECT 1', readsFrom: {_db.adjustments, _db.users})
      .watch()
      .asyncMap((_) => history(itemId));

  // ---------- writes ----------

  Future<Item?> _findStock(
    String productId,
    String locationId,
    String? expiresOn,
  ) async {
    final rows =
        await (_db.select(_db.items)
              ..where(
                (i) =>
                    i.productId.equals(productId) &
                    i.locationId.equals(locationId) &
                    i.deletedAt.isNull() &
                    (expiresOn == null
                        ? i.expiresOn.isNull()
                        : i.expiresOn.equals(expiresOn)),
              )
              ..orderBy([(i) => OrderingTerm.desc(i.quantity)])
              ..limit(1))
            .get();
    return rows.isEmpty ? null : rows.first;
  }

  Future<Item> _createItem(
    String productId,
    String locationId,
    String? expiresOn,
    String unit,
  ) async {
    final item = Item(
      id: newId(),
      productId: productId,
      locationId: locationId,
      quantity: 0,
      unit: unit,
      expiresOn: expiresOn,
      note: null,
      addedBy: _c.currentUserId,
      updatedAt: _c.now(),
      deletedAt: null,
      rev: 0,
    );
    await _db.into(_db.items).insert(item);
    await _c.enqueue('item', 'upsert', item.id, itemToWire(item));
    return item;
  }

  /// Writes an adjustment row + outbox entry and applies the delta to the
  /// local quantity. Must run inside [RepoContext.write].
  Future<void> _applyDelta(String itemId, double delta) async {
    final adj = Adjustment(
      id: newId(),
      itemId: itemId,
      delta: delta,
      userId: _c.currentUserId,
      at: _c.now(),
      rev: 0,
    );
    await _db.into(_db.adjustments).insert(adj);
    await _db.customUpdate(
      'UPDATE items SET quantity = quantity + ? WHERE id = ?',
      variables: [Variable.withReal(delta), Variable.withString(itemId)],
      updates: {_db.items},
      updateKind: UpdateKind.update,
    );
    await _c.enqueue('adjustment', 'create', adj.id, adjustmentToWire(adj));
  }

  /// Adds [qty] of a product at a location: merges into the existing
  /// non-deleted item with the same product + location + expiry, else
  /// creates one (item upsert + adjustment).
  Future<UndoToken> addOne(
    String productId,
    String locationId, {
    DateTime? expiresOn,
    double qty = 1,
    String? unit,
  }) {
    if (qty <= 0) {
      throw ArgumentError.value(qty, 'qty', 'must be > 0');
    }
    final exp = expiresOn == null ? null : fmtDate(expiresOn);
    return _c.write(() async {
      final product = await (_db.select(
        _db.products,
      )..where((p) => p.id.equals(productId))).getSingleOrNull();
      if (product == null) {
        throw const RepoException('not_found', 'Product not found');
      }
      final loc = await (_db.select(
        _db.locations,
      )..where((l) => l.id.equals(locationId))).getSingleOrNull();
      if (loc == null || loc.deletedAt != null) {
        throw const RepoException('not_found', 'Location not found');
      }
      var item = await _findStock(productId, locationId, exp);
      final created = item == null;
      item ??= await _createItem(
        productId,
        locationId,
        exp,
        unit ?? product.defaultUnit,
      );
      await _applyDelta(item.id, qty);
      return UndoToken(
        itemId: item.id,
        adjustments: [AppliedAdjustment(item.id, qty)],
        createdItem: created,
      );
    });
  }

  /// Removes [qty] (default 1, capped at what is in stock) of a product at a
  /// location, taking from the earliest-expiring stock first. Returns null if
  /// nothing is in stock there.
  Future<UndoToken?> removeOne(
    String productId,
    String locationId, {
    double qty = 1,
  }) {
    return _c.write(() async {
      final rows =
          await (_db.select(_db.items)..where(
                (i) =>
                    i.productId.equals(productId) &
                    i.locationId.equals(locationId) &
                    i.deletedAt.isNull() &
                    i.quantity.isBiggerThanValue(0),
              ))
              .get();
      if (rows.isEmpty) return null;
      rows.sort((a, b) {
        if (a.expiresOn == b.expiresOn) return 0;
        if (a.expiresOn == null) return 1;
        if (b.expiresOn == null) return -1;
        return a.expiresOn!.compareTo(b.expiresOn!);
      });
      final item = rows.first;
      final d = -math.min(qty, item.quantity);
      await _applyDelta(item.id, d);
      return UndoToken(
        itemId: item.id,
        adjustments: [AppliedAdjustment(item.id, d)],
      );
    });
  }

  /// Applies a quantity change to one item (any sign).
  Future<UndoToken> adjust(String itemId, double delta) {
    return _c.write(() async {
      final it = await getById(itemId);
      if (it == null || it.deletedAt != null) {
        throw const RepoException('not_found', 'Item not found');
      }
      await _applyDelta(itemId, delta);
      return UndoToken(
        itemId: itemId,
        adjustments: [AppliedAdjustment(itemId, delta)],
      );
    });
  }

  /// Moves [qty] (default: everything) of an item to another location.
  ///
  /// - Whole stock and no matching stock at the target: the item is simply
  ///   relocated (one item upsert).
  /// - Otherwise (partial, or the target already has same product+expiry):
  ///   a -qty adjustment on the source and +qty on the target item (merged
  ///   or newly created).
  Future<UndoToken> moveItem(
    String itemId,
    String newLocationId, {
    double? qty,
  }) {
    return _c.write(() async {
      final src = await getById(itemId);
      if (src == null || src.deletedAt != null) {
        throw const RepoException('not_found', 'Item not found');
      }
      final loc = await (_db.select(
        _db.locations,
      )..where((l) => l.id.equals(newLocationId))).getSingleOrNull();
      if (loc == null || loc.deletedAt != null) {
        throw const RepoException('not_found', 'Location not found');
      }
      if (newLocationId == src.locationId) {
        return UndoToken(itemId: itemId);
      }
      if (qty != null && qty <= 0) {
        throw ArgumentError.value(qty, 'qty', 'must be > 0');
      }
      final whole = qty == null || qty >= src.quantity;
      final target = await _findStock(
        src.productId,
        newLocationId,
        src.expiresOn,
      );
      if (whole && target == null) {
        final next = src.copyWith(
          locationId: newLocationId,
          updatedAt: _c.now(),
        );
        await _db.update(_db.items).replace(next);
        await _c.enqueue('item', 'upsert', itemId, itemToWire(next));
        return UndoToken(
          itemId: itemId,
          relocations: [AppliedRelocation(itemId, src.locationId)],
        );
      }
      final double q = whole ? src.quantity : qty;
      if (q <= 0) {
        // Nothing in stock to transfer.
        return UndoToken(itemId: itemId);
      }
      final created = target == null;
      final dst =
          target ??
          await _createItem(
            src.productId,
            newLocationId,
            src.expiresOn,
            src.unit,
          );
      await _applyDelta(itemId, -q);
      await _applyDelta(dst.id, q);
      return UndoToken(
        itemId: dst.id,
        createdItem: created,
        adjustments: [
          AppliedAdjustment(itemId, -q),
          AppliedAdjustment(dst.id, q),
        ],
      );
    });
  }

  Future<void> _updateItem(String id, Item Function(Item) change) {
    return _c.write(() async {
      final it = await getById(id);
      if (it == null || it.deletedAt != null) {
        throw const RepoException('not_found', 'Item not found');
      }
      final next = change(it).copyWith(updatedAt: _c.now());
      await _db.update(_db.items).replace(next);
      await _c.enqueue('item', 'upsert', id, itemToWire(next));
    });
  }

  /// Sets or clears (null) the expiry date.
  Future<void> setExpiry(String itemId, DateTime? expiresOn) => _updateItem(
    itemId,
    (i) => i.copyWith(
      expiresOn: Value(expiresOn == null ? null : fmtDate(expiresOn)),
    ),
  );

  Future<void> setNote(String itemId, String? note) {
    final n = (note == null || note.trim().isEmpty) ? null : note.trim();
    return _updateItem(itemId, (i) => i.copyWith(note: Value(n)));
  }

  Future<void> setUnit(String itemId, String unit) =>
      _updateItem(itemId, (i) => i.copyWith(unit: unit));

  /// Tombstones an item (normally not needed; items just reach quantity 0).
  Future<void> delete(String itemId) {
    return _c.write(() async {
      final it = await getById(itemId);
      if (it == null || it.deletedAt != null) return;
      final now = _c.now();
      await _db
          .update(_db.items)
          .replace(it.copyWith(deletedAt: Value(now), updatedAt: now));
      await _c.enqueue('item', 'delete', itemId, deleteWire(itemId, now));
    });
  }

  /// Reverts an operation by applying the inverse adjustments (and moving
  /// relocated items back).
  Future<void> undo(UndoToken token) {
    return _c.write(() async {
      for (final a in token.adjustments.reversed) {
        await _applyDelta(a.itemId, -a.delta);
      }
      for (final r in token.relocations) {
        final it = await getById(r.itemId);
        if (it == null || it.deletedAt != null) continue;
        final next = it.copyWith(
          locationId: r.fromLocationId,
          updatedAt: _c.now(),
        );
        await _db.update(_db.items).replace(next);
        await _c.enqueue('item', 'upsert', it.id, itemToWire(next));
      }
    });
  }
}
