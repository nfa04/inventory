// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/prefs.dart';
import '../../core/providers.dart';
import '../../data/repos/item_repo.dart';
import '../common/app_bar_actions.dart';
import '../common/dialogs.dart';
import '../common/empty_state.dart';
import '../common/errors.dart';
import '../common/expiry.dart';
import '../common/hiding_fab.dart';
import '../common/item_row.dart';
import '../common/location_picker.dart';
import '../common/new_location_dialog.dart';
import '../common/product_image.dart';
import '../locations/location_providers.dart';
import 'add_item_sheet.dart';
import 'inventory_providers.dart';
import 'item_detail_screen.dart';

const _paneWidth = 400.0;

/// List width from which a table replaces the rows, and gains a note column.
const _tableMinWidth = 680.0;
const _tableNoteMinWidth = 860.0;

/// Available width from which "Add item" fits in the app bar.
const _wideMinWidth = 840.0;

/// Available width from which a tapped item opens beside the table. The table
/// must still fit then, so that selecting never turns it into another layout.
const kDetailPaneMinWidth = _tableMinWidth + _paneWidth + 1;

class InventoryScreen extends ConsumerWidget {
  const InventoryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Before the first location exists, creating it is the only next step.
    final firstRun = ref.watch(locationTreeProvider).value?.isEmpty ?? false;
    final selected = ref.watch(selectedItemProvider);
    return HidingFab(
      builder: (context, showFab) => LayoutBuilder(
        builder: (context, c) {
          final wide = c.maxWidth >= _wideMinWidth;
          final selectable = c.maxWidth >= kDetailPaneMinWidth;
          final pane = selectable && selected != null;
          return Scaffold(
            appBar: AppBar(
              title: const Text('Inventory'),
              actions: [
                if (wide && !firstRun)
                  FilledButton.icon(
                    key: const Key('addItem'),
                    onPressed: () => showAddItemSheet(context),
                    icon: const Icon(Icons.add),
                    label: const Text('Add item'),
                  ),
                if (wide) const SizedBox(width: 8),
                ...appBarActions(context),
              ],
            ),
            floatingActionButton: wide || firstRun || !showFab
                ? null
                : FloatingActionButton.extended(
                    heroTag: null, // several tabs are alive at once
                    key: const Key('addItem'),
                    onPressed: () => showAddItemSheet(context),
                    icon: const Icon(Icons.add),
                    label: const Text('Add item'),
                  ),
            // Always a row, so the list keeps its place when the pane opens.
            body: Row(
              children: [
                Expanded(
                  child: _Browser(
                    width: c.maxWidth - (pane ? _paneWidth + 1 : 0),
                    selectable: selectable,
                    showSearch: !firstRun,
                  ),
                ),
                if (pane) ...[
                  const VerticalDivider(width: 1),
                  SizedBox(
                    width: _paneWidth,
                    child: _DetailPane(itemId: selected),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}

class _DetailPane extends ConsumerWidget {
  const _DetailPane({required this.itemId});
  final String itemId;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
          child: Row(
            children: [
              IconButton(
                key: const Key('closePane'),
                tooltip: 'Close details',
                icon: const Icon(Icons.close),
                onPressed: () =>
                    ref.read(selectedItemProvider.notifier).select(null),
              ),
              const Spacer(),
              ItemMenu(itemId: itemId, embedded: true),
            ],
          ),
        ),
        Expanded(
          child: ItemDetailView(key: ValueKey(itemId), itemId: itemId),
        ),
      ],
    );
  }
}

/// Search, filters and the resulting list or table.
class _Browser extends ConsumerWidget {
  const _Browser({
    required this.width,
    required this.selectable,
    required this.showSearch,
  });
  final double width;

  /// Tapping selects for the detail pane instead of opening a page.
  final bool selectable;
  final bool showSearch;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final filter = ref.watch(inventoryFilterProvider);
    final items = ref.watch(inventoryItemsProvider);
    final selected = selectable ? ref.watch(selectedItemProvider) : null;
    final onSelect = selectable
        ? ref.read(selectedItemProvider.notifier).select
        : (String id) => context.push('/item/$id');

    final table = width >= _tableMinWidth && !filter.groupByProduct;

    return Column(
      children: [
        // The table is sorted with its own headers.
        if (showSearch) _SearchAndFilters(showSort: !table),
        Expanded(
          child: items.when(
            // Keep the old rows while typing instead of flashing a spinner.
            skipLoadingOnReload: true,
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => Center(child: Text(friendlyError(e))),
            data: (data) => data.isEmpty
                ? const _Empty()
                : RefreshIndicator(
                    onRefresh: () => ref.read(syncEngineProvider).syncNow(),
                    child: table
                        ? _ItemTable(
                            items: data,
                            selectedId: selected,
                            onSelect: onSelect,
                            showNote:
                                width >= _tableNoteMinWidth &&
                                data.any((v) => (v.item.note ?? '').isNotEmpty),
                          )
                        : _ItemList(
                            items: data,
                            group: filter.groupByProduct,
                            selectedId: selected,
                            onSelect: onSelect,
                          ),
                  ),
          ),
        ),
      ],
    );
  }
}

class _Empty extends ConsumerWidget {
  const _Empty();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final filter = ref.watch(inventoryFilterProvider);
    if (filter.isNarrowed) {
      return EmptyState(
        icon: Icons.search_off,
        title: 'Nothing matches',
        message: filter.hideOutOfStock
            ? 'Items that ran out are hidden. You can show them under More.'
            : null,
        actions: [
          FilledButton.tonal(
            onPressed: () => ref
                .read(inventoryFilterProvider.notifier)
                .update((f) => f.copyWith(search: '', clearLocation: true)),
            child: const Text('Clear search and filters'),
          ),
        ],
      );
    }
    final tree = ref.watch(locationTreeProvider).value;
    if (tree != null && tree.isEmpty) {
      return EmptyState(
        icon: Icons.add_location_alt_outlined,
        title: 'Where do you keep things?',
        message:
            'Start with a place such as a fridge or pantry. '
            'Then add what is in it.',
        actions: [
          FilledButton.icon(
            key: const Key('firstLocation'),
            onPressed: () => showNewLocationDialog(context),
            icon: const Icon(Icons.add),
            label: const Text('Create your first location'),
          ),
        ],
      );
    }
    return EmptyState(
      icon: Icons.kitchen_outlined,
      title: 'Nothing in stock',
      message: 'Scan a barcode, or add something by name.',
      actions: [
        FilledButton.icon(
          onPressed: () => context.go('/scan'),
          icon: const Icon(Icons.qr_code_scanner),
          label: const Text('Scan'),
        ),
        FilledButton.tonalIcon(
          onPressed: () => showAddItemSheet(context),
          icon: const Icon(Icons.add),
          label: const Text('Add item'),
        ),
      ],
    );
  }
}

class _SearchAndFilters extends ConsumerStatefulWidget {
  const _SearchAndFilters({required this.showSort});
  final bool showSort;
  @override
  ConsumerState<_SearchAndFilters> createState() => _SearchAndFiltersState();
}

class _SearchAndFiltersState extends ConsumerState<_SearchAndFilters> {
  late final _search = TextEditingController(
    text: ref.read(inventoryFilterProvider).search,
  );
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _setSearch(String v) => ref
      .read(inventoryFilterProvider.notifier)
      .update((f) => f.copyWith(search: v.trim()));

  void _onChanged(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 200), () => _setSearch(v));
  }

  Future<void> _pickLocation() async {
    final pick = await showLocationPicker(context, title: 'Show items in…');
    if (pick?.location == null || !mounted) return;
    ref
        .read(inventoryFilterProvider.notifier)
        .update((f) => f.copyWith(locationId: pick!.location!.id));
  }

  @override
  Widget build(BuildContext context) {
    final filter = ref.watch(inventoryFilterProvider);
    final ctl = ref.read(inventoryFilterProvider.notifier);
    // Cleared from elsewhere (e.g. the "nothing matches" button).
    ref.listen(inventoryFilterProvider.select((f) => f.search), (_, s) {
      if (s.isEmpty && _search.text.trim().isNotEmpty) {
        _debounce?.cancel();
        _search.clear();
      }
    });
    final location = (ref.watch(locationTreeProvider).value ?? const []).find(
      filter.locationId,
    );
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: ListenableBuilder(
            listenable: _search,
            builder: (context, _) => SearchBar(
              key: const Key('inventorySearch'),
              controller: _search,
              hintText: 'Search name, brand, place or note',
              leading: const Padding(
                padding: EdgeInsets.only(left: 8),
                child: Icon(Icons.search),
              ),
              trailing: [
                if (_search.text.isNotEmpty)
                  IconButton(
                    tooltip: 'Clear search',
                    icon: const Icon(Icons.close),
                    onPressed: () {
                      _debounce?.cancel();
                      _search.clear();
                      _setSearch('');
                    },
                  ),
              ],
              onChanged: _onChanged,
              onSubmitted: (v) {
                _debounce?.cancel();
                _setSearch(v);
              },
            ),
          ),
        ),
        SizedBox(
          height: 52,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            children: [
              _slot(
                filter.locationId == null
                    ? FilterChip(
                        key: const Key('locationFilter'),
                        avatar: const Icon(Icons.place_outlined, size: 18),
                        label: const Text('Location'),
                        onSelected: (_) => _pickLocation(),
                      )
                    : InputChip(
                        key: const Key('locationFilter'),
                        selected: true,
                        showCheckmark: false,
                        avatar: const Icon(Icons.place, size: 18),
                        label: Text(location?.location.name ?? 'Location'),
                        onPressed: _pickLocation,
                        deleteButtonTooltipMessage: 'Show all locations',
                        onDeleted: () =>
                            ctl.update((f) => f.copyWith(clearLocation: true)),
                      ),
              ),
              if (widget.showSort)
                _slot(
                  MenuAnchor(
                    menuChildren: [
                      for (final s in ItemSort.values)
                        MenuItemButton(
                          key: ValueKey('sort-${s.name}'),
                          leadingIcon: Icon(
                            filter.sort != s
                                ? null
                                : filter.descending
                                ? Icons.arrow_downward
                                : Icons.arrow_upward,
                          ),
                          onPressed: () => ctl.sortBy(s),
                          child: Text(s.label),
                        ),
                    ],
                    builder: (context, menu, _) => ActionChip(
                      key: const Key('sortChip'),
                      avatar: Icon(
                        filter.descending
                            ? Icons.arrow_downward
                            : Icons.arrow_upward,
                        size: 18,
                      ),
                      label: Text('Sort: ${filter.sort.label}'),
                      tooltip: 'Sort order',
                      onPressed: () => menu.isOpen ? menu.close() : menu.open(),
                    ),
                  ),
                ),
              _slot(
                MenuAnchor(
                  menuChildren: [
                    CheckboxMenuButton(
                      key: const Key('groupToggle'),
                      value: filter.groupByProduct,
                      onChanged: (v) => ctl.update(
                        (f) => f.copyWith(groupByProduct: v ?? false),
                      ),
                      child: const Text('Group by product'),
                    ),
                    CheckboxMenuButton(
                      key: const Key('showOutToggle'),
                      value: !filter.hideOutOfStock,
                      onChanged: (v) => ctl.update(
                        (f) => f.copyWith(hideOutOfStock: !(v ?? false)),
                      ),
                      child: const Text('Show items that ran out'),
                    ),
                  ],
                  builder: (context, menu, _) => FilterChip(
                    key: const Key('moreChip'),
                    showCheckmark: false,
                    selected: filter.groupByProduct || !filter.hideOutOfStock,
                    avatar: const Icon(Icons.tune, size: 18),
                    label: const Text('More'),
                    onSelected: (_) => menu.isOpen ? menu.close() : menu.open(),
                  ),
                ),
              ),
              if (filter.isNarrowed)
                _slot(
                  TextButton(
                    key: const Key('clearFilters'),
                    onPressed: () => ctl.update(
                      (f) => f.copyWith(search: '', clearLocation: true),
                    ),
                    child: const Text('Clear'),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _slot(Widget c) => Padding(
    padding: const EdgeInsets.only(right: 8),
    child: Center(child: c),
  );
}

class _ItemList extends StatelessWidget {
  const _ItemList({
    required this.items,
    required this.group,
    required this.selectedId,
    required this.onSelect,
  });
  final List<ItemView> items;
  final bool group;
  final String? selectedId;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    final groups = group
        ? items.groupListsBy((v) => v.product.id).values.toList()
        : [
            for (final v in items) [v],
          ];
    Widget row(ItemView v, {bool showProduct = true}) => ItemRow(
      key: ValueKey('item-${v.item.id}'),
      view: v,
      showProduct: showProduct,
      selected: v.item.id == selectedId,
      onTap: () => onSelect(v.item.id),
    );
    return ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
      itemCount: groups.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, i) {
        final g = groups[i];
        return g.length > 1
            ? _ProductGroupCard(
                key: PageStorageKey('group-${g.first.product.id}'),
                views: g,
                row: (v) => row(v, showProduct: false),
              )
            : row(g.first);
      },
    );
  }
}

class _ProductGroupCard extends StatelessWidget {
  const _ProductGroupCard({super.key, required this.views, required this.row});
  final List<ItemView> views;
  final Widget Function(ItemView) row;

  @override
  Widget build(BuildContext context) {
    final p = views.first.product;
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final places = views.map((v) => v.item.locationId).toSet().length;
    // Units may differ between entries: only add up what can be added.
    final total = views
        .groupFoldBy<String, double>(
          (v) => v.item.unit,
          (sum, v) => (sum ?? 0) + v.quantity,
        )
        .entries
        .map((e) => qtyText(e.value, e.key))
        .join(' + ');
    return Card(
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        shape: const Border(),
        collapsedShape: const Border(),
        tilePadding: const EdgeInsets.symmetric(horizontal: 12),
        leading: ProductImage(name: p.name, url: p.imageUrl, size: 48),
        title: Text(p.name, style: tt.titleMedium),
        subtitle: Text(
          places == views.length
              ? '$total in $places places'
              : '$total in ${views.length} entries',
          style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
        ),
        children: [for (final v in views) row(v)],
      ),
    );
  }
}

/// Wide layout: sortable table; tapping a row selects or opens the item.
class _ItemTable extends ConsumerWidget {
  const _ItemTable({
    required this.items,
    required this.selectedId,
    required this.onSelect,
    required this.showNote,
  });
  final List<ItemView> items;
  final String? selectedId;
  final ValueChanged<String> onSelect;
  final bool showNote;

  static const _qtyWidth = 160.0;
  static const _expiryWidth = 176.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final filter = ref.watch(inventoryFilterProvider);
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;

    Widget header(String label, ItemSort s) => InkWell(
      key: ValueKey('header-${s.name}'),
      onTap: () => ref.read(inventoryFilterProvider.notifier).sortBy(s),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          children: [
            Flexible(
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: tt.labelLarge?.copyWith(
                  color: filter.sort == s ? cs.primary : cs.onSurfaceVariant,
                ),
              ),
            ),
            if (filter.sort == s)
              Icon(
                filter.descending ? Icons.arrow_downward : Icons.arrow_upward,
                size: 16,
                color: cs.primary,
              ),
          ],
        ),
      ),
    );

    Widget line(List<Widget> cells) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          Expanded(flex: 3, child: cells[0]),
          const SizedBox(width: 12),
          Expanded(flex: 2, child: cells[1]),
          const SizedBox(width: 12),
          SizedBox(width: _qtyWidth, child: cells[2]),
          const SizedBox(width: 12),
          SizedBox(width: _expiryWidth, child: cells[3]),
          if (showNote) ...[
            const SizedBox(width: 12),
            Expanded(flex: 2, child: cells[4]),
          ],
        ],
      ),
    );

    return Card(
      key: const Key('inventoryTable'),
      clipBehavior: Clip.antiAlias,
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      child: Column(
        children: [
          line([
            header('Product', ItemSort.name),
            header('Location', ItemSort.location),
            header('Quantity', ItemSort.quantity),
            header('Expires', ItemSort.expiry),
            Text(
              'Note',
              style: tt.labelLarge?.copyWith(color: cs.onSurfaceVariant),
            ),
          ]),
          const Divider(height: 1),
          Expanded(
            child: ListView.separated(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.only(bottom: 96),
              itemCount: items.length,
              separatorBuilder: (_, _) => Divider(
                height: 1,
                color: cs.outlineVariant.withValues(alpha: 0.4),
              ),
              itemBuilder: (context, i) {
                final v = items[i];
                final days = v.daysUntilExpiry();
                return Material(
                  key: ValueKey('item-${v.item.id}'),
                  color: v.item.id == selectedId
                      ? cs.secondaryContainer
                      : Colors.transparent,
                  child: InkWell(
                    onTap: () => onSelect(v.item.id),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: line([
                        Row(
                          children: [
                            ProductImage(
                              name: v.product.name,
                              url: v.product.imageUrl,
                              size: 36,
                              radius: 8,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    v.product.name,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: tt.titleSmall,
                                  ),
                                  if ((v.product.brand ?? '').isNotEmpty)
                                    Text(
                                      v.product.brand!,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: tt.bodySmall?.copyWith(
                                        color: cs.onSurfaceVariant,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        Text(
                          v.locationPath,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: QuantityStepper(view: v),
                        ),
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: days == null
                              ? const Text('—')
                              : ExpiryTag(days: days),
                        ),
                        Text(
                          v.item.note ?? '',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ]),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
