// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/prefs.dart';
import '../../core/providers.dart';
import '../../data/repos/item_repo.dart';

class InventoryFilter {
  const InventoryFilter({
    this.search = '',
    this.locationId,
    this.groupByProduct = false,
    this.hideOutOfStock = true,
    this.sort = ItemSort.name,
    this.descending = false,
  });
  final String search;
  final String? locationId;
  final bool groupByProduct;
  final bool hideOutOfStock;
  final ItemSort sort;
  final bool descending;

  /// True when something narrows the list down.
  bool get isNarrowed => search.isNotEmpty || locationId != null;

  InventoryFilter copyWith({
    String? search,
    String? locationId,
    bool clearLocation = false,
    bool? groupByProduct,
    bool? hideOutOfStock,
    ItemSort? sort,
    bool? descending,
  }) => InventoryFilter(
    search: search ?? this.search,
    locationId: clearLocation ? null : (locationId ?? this.locationId),
    groupByProduct: groupByProduct ?? this.groupByProduct,
    hideOutOfStock: hideOutOfStock ?? this.hideOutOfStock,
    sort: sort ?? this.sort,
    descending: descending ?? this.descending,
  );
}

class InventoryFilterController extends Notifier<InventoryFilter> {
  @override
  InventoryFilter build() {
    final p = ref.read(uiPrefsProvider);
    return InventoryFilter(
      sort: p.inventorySort,
      descending: p.inventorySortDescending,
      groupByProduct: p.inventoryGrouped,
    );
  }

  /// Sort order and grouping are remembered; search and filters are not.
  void update(InventoryFilter Function(InventoryFilter) f) {
    final old = state;
    state = f(old);
    if (old.sort != state.sort ||
        old.descending != state.descending ||
        old.groupByProduct != state.groupByProduct) {
      ref
          .read(uiPrefsProvider)
          .setInventoryView(
            state.sort,
            descending: state.descending,
            grouped: state.groupByProduct,
          );
    }
  }

  /// Sorts by [s]; choosing the current one again reverses the order.
  void sortBy(ItemSort s) => update(
    (f) => f.copyWith(sort: s, descending: f.sort == s && !f.descending),
  );
}

final inventoryFilterProvider =
    NotifierProvider<InventoryFilterController, InventoryFilter>(
      InventoryFilterController.new,
    );

/// Sorted copy of [items]. Items without an expiry date always come last when
/// sorting by expiry; equal items are ordered by name.
List<ItemView> sortItems(
  List<ItemView> items,
  ItemSort sort, {
  bool descending = false,
}) {
  int name(ItemView a, ItemView b) =>
      a.product.name.toLowerCase().compareTo(b.product.name.toLowerCase());
  final dir = descending ? -1 : 1;
  int compare(ItemView a, ItemView b) {
    final int c;
    switch (sort) {
      case ItemSort.name:
        c = dir * name(a, b);
      case ItemSort.expiry:
        final x = a.item.expiresOn, y = b.item.expiresOn;
        if (x == null || y == null) {
          c = x == y ? 0 : (x == null ? 1 : -1);
        } else {
          c = dir * x.compareTo(y);
        }
      case ItemSort.quantity:
        c = dir * a.quantity.compareTo(b.quantity);
      case ItemSort.location:
        c =
            dir *
            a.locationPath.toLowerCase().compareTo(
              b.locationPath.toLowerCase(),
            );
    }
    if (c != 0) return c;
    final n = name(a, b);
    return n != 0 ? n : a.item.id.compareTo(b.item.id);
  }

  return [...items]..sort(compare);
}

final inventoryItemsProvider = StreamProvider.autoDispose<List<ItemView>>((
  ref,
) {
  final f = ref.watch(inventoryFilterProvider);
  return ref
      .watch(itemRepoProvider)
      .watchItems(
        locationId: f.locationId,
        search: f.search,
        includeOutOfStock: !f.hideOutOfStock,
      )
      .map((l) => sortItems(l, f.sort, descending: f.descending));
});

final expiringItemsProvider = StreamProvider.autoDispose<List<ItemView>>(
  (ref) => ref.watch(itemRepoProvider).watchExpiring(7),
);

/// One item (even out of stock) as a view; null once it is gone.
final itemViewProvider = StreamProvider.autoDispose.family<ItemView?, String>((
  ref,
  id,
) {
  return ref
      .watch(itemRepoProvider)
      .watchItems(includeOutOfStock: true)
      .map((l) => l.where((v) => v.item.id == id).firstOrNull);
});

final historyProvider = StreamProvider.autoDispose
    .family<List<HistoryEntry>, String>(
      (ref, id) => ref.watch(itemRepoProvider).watchHistory(id),
    );

/// Selected item id in the wide master/detail layout.
class SelectedItem extends Notifier<String?> {
  @override
  String? build() => null;
  void select(String? id) => state = id;
}

final selectedItemProvider = NotifierProvider<SelectedItem, String?>(
  SelectedItem.new,
);
