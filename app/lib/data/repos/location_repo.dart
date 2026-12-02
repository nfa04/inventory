// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:drift/drift.dart';

import '../../core/ids.dart';
import '../db/database.dart';
import '../wire_mapping.dart';
import 'repo_support.dart';

const pathSeparator = ' › ';

/// A node of the location tree with item counts.
class LocationNode {
  LocationNode({
    required this.location,
    required this.path,
    required this.depth,
    required this.children,
    required this.itemCount,
    required this.totalItemCount,
  });
  final Location location;

  /// "Kitchen › Pantry › Shelf 2"
  final String path;
  final int depth;
  final List<LocationNode> children;

  /// Number of in-stock items (quantity > 0) directly in this location.
  final int itemCount;

  /// [itemCount] including all descendants.
  final int totalItemCount;

  /// This node followed by all descendants, depth-first.
  Iterable<LocationNode> flatten() sync* {
    yield this;
    for (final c in children) {
      yield* c.flatten();
    }
  }
}

/// Builds "A › B › C" for [id] from a full id->location map.
String locationPathFromMap(Map<String, Location> byId, String id) {
  final parts = <String>[];
  var cur = byId[id];
  var guard = 0;
  while (cur != null && guard++ < 64) {
    parts.add(cur.name);
    cur = cur.parentId == null ? null : byId[cur.parentId];
  }
  return parts.reversed.join(pathSeparator);
}

class LocationRepo {
  LocationRepo(this._c);
  final RepoContext _c;
  AppDatabase get _db => _c.db;

  Future<Map<String, Location>> _allById() async {
    final all = await _db.select(_db.locations).get();
    return {for (final l in all) l.id: l};
  }

  /// Nested tree of non-deleted locations (roots), with item counts. Emits
  /// again whenever locations or items change.
  Stream<List<LocationNode>> watchTree() {
    return _db
        .customSelect('SELECT 1', readsFrom: {_db.locations, _db.items})
        .watch()
        .asyncMap((_) => _buildTree());
  }

  Future<List<LocationNode>> _buildTree() async {
    final all =
        await (_db.select(_db.locations)
              ..where((l) => l.deletedAt.isNull())
              ..orderBy([
                (l) => OrderingTerm.asc(l.sort),
                (l) => OrderingTerm.asc(l.name),
              ]))
            .get();
    final items =
        await (_db.select(_db.items)..where(
              (i) => i.deletedAt.isNull() & i.quantity.isBiggerThanValue(0),
            ))
            .get();
    final counts = <String, int>{};
    for (final i in items) {
      counts[i.locationId] = (counts[i.locationId] ?? 0) + 1;
    }
    final byParent = <String?, List<Location>>{};
    final ids = {for (final l in all) l.id};
    for (final l in all) {
      // Orphans (parent missing/deleted) are shown as roots.
      final p = (l.parentId != null && ids.contains(l.parentId))
          ? l.parentId
          : null;
      (byParent[p] ??= []).add(l);
    }
    final byId = {for (final l in all) l.id: l};

    LocationNode build(Location l, int depth, Set<String> seen) {
      final kids = <LocationNode>[];
      if (seen.add(l.id)) {
        for (final c in byParent[l.id] ?? const <Location>[]) {
          kids.add(build(c, depth + 1, seen));
        }
      }
      final own = counts[l.id] ?? 0;
      return LocationNode(
        location: l,
        path: locationPathFromMap(byId, l.id),
        depth: depth,
        children: kids,
        itemCount: own,
        totalItemCount: own + kids.fold(0, (s, k) => s + k.totalItemCount),
      );
    }

    return [
      for (final r in byParent[null] ?? const <Location>[]) build(r, 0, {}),
    ];
  }

  Future<Location?> getById(String id) => (_db.select(
    _db.locations,
  )..where((l) => l.id.equals(id))).getSingleOrNull();

  /// Non-deleted location with this label [code], or null.
  Future<Location?> findByCode(String code) =>
      (_db.select(_db.locations)
            ..where((l) => l.code.equals(code.trim()) & l.deletedAt.isNull())
            ..limit(1))
          .getSingleOrNull();

  /// "Kitchen › Pantry › Shelf 2" ('' if unknown).
  Future<String> pathOf(String id) async =>
      locationPathFromMap(await _allById(), id);

  /// Flat list of all non-deleted locations with their paths (for pickers).
  Future<List<({Location location, String path})>> listWithPaths() async {
    final byId = await _allById();
    final list = byId.values.where((l) => l.deletedAt == null).toList()
      ..sort(
        (a, b) => locationPathFromMap(byId, a.id).toLowerCase().compareTo(
          locationPathFromMap(byId, b.id).toLowerCase(),
        ),
      );
    return [
      for (final l in list)
        (location: l, path: locationPathFromMap(byId, l.id)),
    ];
  }

  /// Creates a location (root if [parentId] is null). Returns its id.
  Future<String> create(String name, String? parentId) async {
    final n = name.trim();
    if (n.isEmpty) {
      throw const RepoException('validation', 'Name must not be empty');
    }
    return _c.write(() async {
      if (parentId != null) {
        final p = await getById(parentId);
        if (p == null || p.deletedAt != null) {
          throw const RepoException('not_found', 'Parent location not found');
        }
      }
      final siblings =
          await (_db.select(_db.locations)..where(
                (l) =>
                    l.deletedAt.isNull() &
                    (parentId == null
                        ? l.parentId.isNull()
                        : l.parentId.equals(parentId)),
              ))
              .get();
      final sort = siblings.isEmpty
          ? 0
          : siblings.map((s) => s.sort).reduce((a, b) => a > b ? a : b) + 1;
      final row = Location(
        id: newId(),
        parentId: parentId,
        name: n,
        code: null,
        sort: sort,
        updatedAt: _c.now(),
        deletedAt: null,
        rev: 0,
      );
      await _db.into(_db.locations).insert(row);
      await _c.enqueue('location', 'upsert', row.id, locationToWire(row));
      return row.id;
    });
  }

  Future<void> _update(String id, Location Function(Location) change) {
    return _c.write(() async {
      final cur = await getById(id);
      if (cur == null || cur.deletedAt != null) {
        throw const RepoException('not_found', 'Location not found');
      }
      final next = change(cur).copyWith(updatedAt: _c.now());
      await _db.update(_db.locations).replace(next);
      await _c.enqueue('location', 'upsert', id, locationToWire(next));
    });
  }

  Future<void> rename(String id, String name) async {
    final n = name.trim();
    if (n.isEmpty) {
      throw const RepoException('validation', 'Name must not be empty');
    }
    await _update(id, (l) => l.copyWith(name: n));
  }

  /// Re-parents [id] under [newParentId] (null = root). Refuses cycles.
  Future<void> move(String id, String? newParentId) async {
    if (newParentId != null) {
      final byId = await _allById();
      var cur = byId[newParentId];
      var guard = 0;
      while (cur != null && guard++ < 64) {
        if (cur.id == id) {
          throw const RepoException(
            'cycle',
            'A location cannot be moved into itself',
          );
        }
        cur = cur.parentId == null ? null : byId[cur.parentId];
      }
      final p = byId[newParentId];
      if (p == null || p.deletedAt != null) {
        throw const RepoException('not_found', 'Parent location not found');
      }
    }
    await _update(id, (l) => l.copyWith(parentId: Value(newParentId)));
  }

  Future<void> setSort(String id, int sort) =>
      _update(id, (l) => l.copyWith(sort: sort));

  /// Tombstones a location. Refuses if it has non-deleted child locations or
  /// in-stock items. Out-of-stock (quantity <= 0) items are tombstoned with it.
  Future<void> delete(String id) {
    return _c.write(() async {
      final cur = await getById(id);
      if (cur == null || cur.deletedAt != null) {
        throw const RepoException('not_found', 'Location not found');
      }
      final kids = await (_db.select(
        _db.locations,
      )..where((l) => l.parentId.equals(id) & l.deletedAt.isNull())).get();
      if (kids.isNotEmpty) {
        throw const RepoException(
          'has_children',
          'Location still has sub-locations',
        );
      }
      final items = await (_db.select(
        _db.items,
      )..where((i) => i.locationId.equals(id) & i.deletedAt.isNull())).get();
      if (items.any((i) => i.quantity > 0)) {
        throw const RepoException('has_items', 'Location still contains items');
      }
      final now = _c.now();
      for (final i in items) {
        await _db
            .update(_db.items)
            .replace(i.copyWith(deletedAt: Value(now), updatedAt: now));
        await _c.enqueue('item', 'delete', i.id, deleteWire(i.id, now));
      }
      await _db
          .update(_db.locations)
          .replace(cur.copyWith(deletedAt: Value(now), updatedAt: now));
      await _c.enqueue('location', 'delete', id, deleteWire(id, now));
    });
  }

  /// Assigns (or clears, with null/empty) the label [code] of a location.
  /// Refuses a code already used by another non-deleted local location.
  Future<void> assignCode(String id, String? code) {
    final c = code?.trim();
    final value = (c == null || c.isEmpty) ? null : c;
    return _c.write(() async {
      if (value != null) {
        final clash =
            await (_db.select(_db.locations)..where(
                  (l) =>
                      l.code.equals(value) &
                      l.deletedAt.isNull() &
                      l.id.equals(id).not(),
                ))
                .get();
        if (clash.isNotEmpty) {
          throw RepoException(
            'code_in_use',
            'Code already assigned to "${clash.first.name}"',
          );
        }
      }
      final cur = await getById(id);
      if (cur == null || cur.deletedAt != null) {
        throw const RepoException('not_found', 'Location not found');
      }
      final next = cur.copyWith(code: Value(value), updatedAt: _c.now());
      await _db.update(_db.locations).replace(next);
      await _c.enqueue('location', 'upsert', id, locationToWire(next));
    });
  }
}
