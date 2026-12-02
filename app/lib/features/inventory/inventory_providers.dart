// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../data/repos/item_repo.dart';

class InventoryFilter {
  const InventoryFilter({
    this.search = '',
    this.locationId,
    this.groupByProduct = false,
    this.hideOutOfStock = true,
  });
  final String search;
  final String? locationId;
  final bool groupByProduct;
  final bool hideOutOfStock;

  InventoryFilter copyWith({
    String? search,
    String? locationId,
    bool clearLocation = false,
    bool? groupByProduct,
    bool? hideOutOfStock,
  }) => InventoryFilter(
    search: search ?? this.search,
    locationId: clearLocation ? null : (locationId ?? this.locationId),
    groupByProduct: groupByProduct ?? this.groupByProduct,
    hideOutOfStock: hideOutOfStock ?? this.hideOutOfStock,
  );
}

class InventoryFilterController extends Notifier<InventoryFilter> {
  @override
  InventoryFilter build() => const InventoryFilter();
  void update(InventoryFilter Function(InventoryFilter) f) => state = f(state);
}

final inventoryFilterProvider =
    NotifierProvider<InventoryFilterController, InventoryFilter>(
      InventoryFilterController.new,
    );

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
      );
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
