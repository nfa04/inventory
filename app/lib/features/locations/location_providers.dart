// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../data/repos/item_repo.dart';
import '../../data/repos/location_repo.dart';

/// Root locations with nested children and item counts.
final locationTreeProvider = StreamProvider.autoDispose<List<LocationNode>>(
  (ref) => ref.watch(locationRepoProvider).watchTree(),
);

/// "1 item" / "3 items" / "Empty".
String itemCountText(int n) => switch (n) {
  0 => 'Empty',
  1 => '1 item',
  _ => '$n items',
};

/// The icon of a location wherever it is listed: a room at the top, shelves
/// when it holds other locations, else a box.
IconData locationIcon(LocationNode n) => n.depth == 0
    ? Icons.meeting_room_outlined
    : n.children.isNotEmpty
    ? Icons.shelves
    : Icons.inventory_2_outlined;

extension LocationTree on List<LocationNode> {
  List<LocationNode> get allNodes => [for (final r in this) ...r.flatten()];
  LocationNode? find(String? id) =>
      allNodes.firstWhereOrNull((n) => n.location.id == id);
}

/// In-stock items of one location; [withSub] includes everything below it.
final locationItemsProvider = StreamProvider.autoDispose
    .family<List<ItemView>, ({String id, bool withSub})>((ref, q) {
      final items = ref.watch(itemRepoProvider).watchItems(locationId: q.id);
      return q.withSub
          ? items
          : items.map(
              (l) => l.where((v) => v.item.locationId == q.id).toList(),
            );
    });
