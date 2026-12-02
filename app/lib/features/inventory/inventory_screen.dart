// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/providers.dart';
import '../../data/repos/item_repo.dart';
import '../../data/repos/location_repo.dart';
import '../common/expiry.dart';
import '../common/location_picker.dart';
import '../common/product_image.dart';
import '../common/sync_indicator.dart';
import 'inventory_providers.dart';
import 'item_detail_screen.dart';

String qtyText(double q, [String unit = '']) {
  final s = q == q.roundToDouble() ? q.toInt().toString() : q.toString();
  return unit.isEmpty || unit == 'pcs' ? s : '$s $unit';
}

/// Width from which the table + detail pane layout is used.
const kWideInventoryWidth = 1000.0;

class InventoryScreen extends ConsumerWidget {
  const InventoryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final filter = ref.watch(inventoryFilterProvider);
    final items = ref.watch(inventoryItemsProvider);
    final wide = MediaQuery.sizeOf(context).width >= kWideInventoryWidth;
    final selected = ref.watch(selectedItemProvider);

    final list = items.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(child: Text('Could not load items: $e')),
      data: (data) => data.isEmpty
          ? _EmptyState(
              filtered: filter.search.isNotEmpty || filter.locationId != null,
            )
          : wide
          ? _ItemTable(items: data, selectedId: selected)
          : RefreshIndicator(
              onRefresh: () => ref.read(syncEngineProvider).syncNow(),
              child: _ItemList(items: data, group: filter.groupByProduct),
            ),
    );

    final body = Column(
      children: [
        const _SearchAndFilters(),
        Expanded(child: list),
      ],
    );

    return Scaffold(
      appBar: AppBar(
        title: const Text('Inventory'),
        actions: const [SyncIndicator(), SizedBox(width: 4)],
      ),
      floatingActionButton: wide
          ? null
          : FloatingActionButton.extended(
              onPressed: () => context.go('/scan'),
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('Scan'),
            ),
      body: wide
          ? Row(
              children: [
                Expanded(child: body),
                const VerticalDivider(width: 1),
                SizedBox(
                  width: 440,
                  child: selected == null
                      ? const Center(child: Text('Select an item'))
                      : ItemDetailView(
                          key: ValueKey(selected),
                          itemId: selected,
                          embedded: true,
                        ),
                ),
              ],
            )
          : body,
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.filtered});
  final bool filtered;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              filtered ? Icons.search_off : Icons.kitchen_outlined,
              size: 64,
              color: cs.outline,
            ),
            const SizedBox(height: 12),
            Text(
              filtered ? 'Nothing matches' : 'Your inventory is empty',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(
              filtered
                  ? 'Try another search or clear the filters.'
                  : 'Tap Scan to add your first item.',
              textAlign: TextAlign.center,
              style: TextStyle(color: cs.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

class _SearchAndFilters extends ConsumerStatefulWidget {
  const _SearchAndFilters();
  @override
  ConsumerState<_SearchAndFilters> createState() => _SearchAndFiltersState();
}

class _SearchAndFiltersState extends ConsumerState<_SearchAndFilters> {
  final _search = SearchController();
  late final Stream<List<LocationNode>> _tree = ref
      .read(locationRepoProvider)
      .watchTree();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _setSearch(String v) => ref
      .read(inventoryFilterProvider.notifier)
      .update((f) => f.copyWith(search: v));

  @override
  Widget build(BuildContext context) {
    final filter = ref.watch(inventoryFilterProvider);
    final ctl = ref.read(inventoryFilterProvider.notifier);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: SearchAnchor.bar(
            searchController: _search,
            barHintText: 'Search products, brands, locations…',
            barTrailing: [
              if (filter.search.isNotEmpty)
                IconButton(
                  tooltip: 'Clear search',
                  icon: const Icon(Icons.close),
                  onPressed: () {
                    _search.clear();
                    _setSearch('');
                  },
                ),
            ],
            onSubmitted: (v) {
              _setSearch(v);
              if (_search.isOpen) _search.closeView(v);
            },
            suggestionsBuilder: (context, controller) async {
              final q = controller.text.trim();
              if (q.isEmpty) return const <Widget>[];
              final found = await ref
                  .read(itemRepoProvider)
                  .watchItems(search: q, includeOutOfStock: true)
                  .first;
              return [
                ListTile(
                  leading: const Icon(Icons.search),
                  title: Text('Search for "$q"'),
                  onTap: () {
                    controller.closeView(q);
                    _setSearch(q);
                  },
                ),
                for (final v in found.take(8))
                  ListTile(
                    leading: ProductImage(
                      url: v.product.imageUrl,
                      size: 40,
                      radius: 8,
                    ),
                    title: Text(v.product.name),
                    subtitle: Text(v.locationPath),
                    onTap: () {
                      controller.closeView(q);
                      this.context.push('/item/${v.item.id}');
                    },
                  ),
              ];
            },
          ),
        ),
        SizedBox(
          height: 48,
          child: StreamBuilder<List<LocationNode>>(
            stream: _tree,
            builder: (context, snap) {
              final roots = snap.data ?? const <LocationNode>[];
              final all = roots.expand((r) => r.flatten()).toList();
              final sel = all.firstWhereOrNull(
                (n) => n.location.id == filter.locationId,
              );
              final selIsRoot = sel != null && roots.contains(sel);
              return ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  _chip(
                    ChoiceChip(
                      label: const Text('All locations'),
                      selected: filter.locationId == null,
                      onSelected: (_) =>
                          ctl.update((f) => f.copyWith(clearLocation: true)),
                    ),
                  ),
                  for (final r in roots)
                    _chip(
                      FilterChip(
                        label: Text(r.location.name),
                        selected: filter.locationId == r.location.id,
                        onSelected: (_) => ctl.update(
                          (f) => f.copyWith(locationId: r.location.id),
                        ),
                      ),
                    ),
                  if (sel != null && !selIsRoot)
                    _chip(
                      FilterChip(
                        label: Text(sel.location.name),
                        selected: true,
                        onSelected: (_) =>
                            ctl.update((f) => f.copyWith(clearLocation: true)),
                      ),
                    ),
                  _chip(
                    ActionChip(
                      avatar: const Icon(Icons.account_tree_outlined, size: 18),
                      label: const Text('Other…'),
                      onPressed: () async {
                        final pick = await showLocationPicker(context);
                        if (pick?.location != null) {
                          ctl.update(
                            (f) => f.copyWith(locationId: pick!.location!.id),
                          );
                        }
                      },
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        SizedBox(
          height: 48,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            children: [
              _chip(
                FilterChip(
                  key: const Key('groupToggle'),
                  avatar: const Icon(Icons.layers_outlined, size: 18),
                  label: const Text('Group by product'),
                  selected: filter.groupByProduct,
                  onSelected: (v) =>
                      ctl.update((f) => f.copyWith(groupByProduct: v)),
                ),
              ),
              _chip(
                FilterChip(
                  key: const Key('hideOutToggle'),
                  avatar: const Icon(Icons.visibility_off_outlined, size: 18),
                  label: const Text('Hide out of stock'),
                  selected: filter.hideOutOfStock,
                  onSelected: (v) =>
                      ctl.update((f) => f.copyWith(hideOutOfStock: v)),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _chip(Widget c) => Padding(
    padding: const EdgeInsets.only(right: 8),
    child: Center(child: c),
  );
}

class _ItemList extends StatelessWidget {
  const _ItemList({required this.items, required this.group});
  final List<ItemView> items;
  final bool group;

  @override
  Widget build(BuildContext context) {
    final groups = group
        ? items.groupListsBy((v) => v.product.id).values.toList()
        : [
            for (final v in items) [v],
          ];
    return ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
      itemCount: groups.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, i) {
        final g = groups[i];
        return group && g.length > 1
            ? _ProductGroupCard(views: g)
            : ItemCard(view: g.first);
      },
    );
  }
}

class ItemCard extends ConsumerWidget {
  const ItemCard({super.key, required this.view, this.dense = false});
  final ItemView view;
  final bool dense;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final days = view.daysUntilExpiry();
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => context.push('/item/${view.item.id}'),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              ProductImage(url: view.product.imageUrl, size: dense ? 44 : 56),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      view.product.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    if ((view.product.brand ?? '').isNotEmpty)
                      Text(
                        view.product.brand!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        const Icon(Icons.place_outlined, size: 14),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            view.locationPath,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                      ],
                    ),
                    if (days != null) ...[
                      const SizedBox(height: 4),
                      ExpiryChip(days: days),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                qtyText(view.quantity, view.item.unit),
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  color: view.inStock
                      ? null
                      : Theme.of(context).colorScheme.outline,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ProductGroupCard extends StatelessWidget {
  const _ProductGroupCard({required this.views});
  final List<ItemView> views;

  @override
  Widget build(BuildContext context) {
    final p = views.first.product;
    final total = views.fold<double>(0, (s, v) => s + v.quantity);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        shape: const Border(),
        collapsedShape: const Border(),
        leading: ProductImage(url: p.imageUrl),
        title: Text(p.name),
        subtitle: Text('${views.length} locations / batches'),
        trailing: Text(
          qtyText(total, views.first.item.unit),
          style: Theme.of(context).textTheme.titleLarge,
        ),
        childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        children: [
          for (final v in views)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: ItemCard(view: v, dense: true),
            ),
        ],
      ),
    );
  }
}

/// Wide layout: sortable-looking data table; selecting a row shows details.
class _ItemTable extends ConsumerWidget {
  const _ItemTable({required this.items, required this.selectedId});
  final List<ItemView> items;
  final String? selectedId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return RefreshIndicator(
      onRefresh: () => ref.read(syncEngineProvider).syncNow(),
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(bottom: 32),
        child: SizedBox(
          width: double.infinity,
          child: DataTable(
            key: const Key('inventoryTable'),
            showCheckboxColumn: false,
            columns: const [
              DataColumn(label: Text('Product')),
              DataColumn(label: Text('Location')),
              DataColumn(label: Text('Qty'), numeric: true),
              DataColumn(label: Text('Expires')),
              DataColumn(label: Text('Note')),
            ],
            rows: [
              for (final v in items)
                DataRow(
                  selected: v.item.id == selectedId,
                  onSelectChanged: (_) =>
                      ref.read(selectedItemProvider.notifier).select(v.item.id),
                  cells: [
                    DataCell(
                      Row(
                        children: [
                          ProductImage(
                            url: v.product.imageUrl,
                            size: 32,
                            radius: 6,
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              v.product.name,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                    DataCell(Text(v.locationPath)),
                    DataCell(Text(qtyText(v.quantity, v.item.unit))),
                    DataCell(
                      v.daysUntilExpiry() == null
                          ? const Text('—')
                          : ExpiryChip(days: v.daysUntilExpiry()!),
                    ),
                    DataCell(Text(v.item.note ?? '')),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}
