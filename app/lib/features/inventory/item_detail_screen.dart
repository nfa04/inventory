// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/providers.dart';
import '../../data/repos/item_repo.dart';
import '../common/dialogs.dart';
import '../common/errors.dart';
import '../common/expiry.dart';
import '../common/item_actions.dart';
import '../common/product_image.dart';
import 'edit_product_sheet.dart';
import 'inventory_providers.dart';

const offAttribution = 'Product data © Open Food Facts contributors, ODbL';

/// History entries shown before "Show all".
const _historyPreview = 5;

class ItemDetailScreen extends StatelessWidget {
  const ItemDetailScreen({super.key, required this.itemId});
  final String itemId;
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(actions: [_ItemMenu(itemId: itemId)]),
      body: ItemDetailView(itemId: itemId),
    );
  }
}

/// Edit and delete buttons for one item.
class _ItemMenu extends ConsumerWidget {
  const _ItemMenu({required this.itemId, this.embedded = false});
  final String itemId;
  final bool embedded;

  Future<void> _delete(BuildContext context, WidgetRef ref, ItemView v) async {
    final messenger = ScaffoldMessenger.of(context);
    final repo = ref.read(itemRepoProvider);
    final selection = ref.read(selectedItemProvider.notifier);
    final ok = await confirmDelete(
      context,
      title: 'Delete ${v.product.name}?',
      message:
          'This removes the entry in ${v.locationPath} on all devices. '
          'If you only used it up, set the quantity to 0 instead.',
    );
    if (!ok) return;
    await guarded(messenger, () async {
      await repo.delete(itemId);
      if (embedded) {
        selection.select(null);
      } else if (context.mounted && context.canPop()) {
        context.pop();
      }
    });
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final v = ref.watch(itemViewProvider(itemId)).value;
    if (v == null) return const SizedBox.shrink();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          key: const Key('editProduct'),
          tooltip: 'Edit name, brand and unit',
          icon: const Icon(Icons.edit_outlined),
          onPressed: () => showEditProductSheet(context, v),
        ),
        IconButton(
          key: const Key('deleteItem'),
          tooltip: 'Delete item',
          icon: const Icon(Icons.delete_outline),
          onPressed: () => _delete(context, ref, v),
        ),
        const SizedBox(width: 4),
      ],
    );
  }
}

/// Item details + actions. [embedded] is the right-hand pane on wide layouts.
class ItemDetailView extends ConsumerStatefulWidget {
  const ItemDetailView({
    super.key,
    required this.itemId,
    this.embedded = false,
  });
  final String itemId;
  final bool embedded;

  @override
  ConsumerState<ItemDetailView> createState() => _ItemDetailViewState();
}

class _ItemDetailViewState extends ConsumerState<ItemDetailView> {
  bool _allHistory = false;

  ItemRepo get _repo => ref.read(itemRepoProvider);

  @override
  Widget build(BuildContext context) {
    return ref
        .watch(itemViewProvider(widget.itemId))
        .when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => Center(child: Text(friendlyError(e))),
          data: (v) => v == null
              ? const Center(child: Text('This item no longer exists.'))
              : _body(v),
        );
  }

  Widget _body(ItemView v) {
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final muted = tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant);
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            if (widget.embedded)
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: _ItemMenu(itemId: widget.itemId, embedded: true),
              ),
            Row(
              children: [
                ProductImage(url: v.product.imageUrl, size: 88, radius: 16),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(v.product.name, style: tt.headlineSmall),
                      if ((v.product.brand ?? '').isNotEmpty)
                        Text(v.product.brand!, style: muted),
                      if ((v.product.barcode ?? '').isNotEmpty)
                        Text(
                          v.product.barcode!,
                          style: tt.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            _quantity(v),
            const SizedBox(height: 12),
            _facts(v),
            const SizedBox(height: 24),
            Text('History', style: tt.titleMedium),
            const SizedBox(height: 8),
            _history(),
            if (v.product.source == 'off') ...[
              const SizedBox(height: 16),
              InkWell(
                onTap: () => launchUrl(
                  Uri.parse('https://world.openfoodfacts.org/'),
                  mode: LaunchMode.externalApplication,
                ),
                child: Text(
                  offAttribution,
                  key: const Key('offAttribution'),
                  style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _quantity(ItemView v) {
    final actions = ref.read(itemActionsProvider);
    final cs = Theme.of(context).colorScheme;
    // Weights and volumes have no sensible step of one.
    final steps = !isMeasuredUnit(v.item.unit);
    return Card(
      color: cs.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            if (steps)
              IconButton.filledTonal(
                key: const Key('qtyMinus'),
                tooltip: 'Remove one',
                iconSize: 28,
                icon: const Icon(Icons.remove),
                onPressed: v.inStock
                    ? () => actions.adjust(context, v, -1)
                    : null,
              ),
            Expanded(
              child: Tooltip(
                message: 'Tap to enter the exact quantity',
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => actions.setQuantity(context, v),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Column(
                      children: [
                        Text(
                          qtyText(v.quantity, v.item.unit),
                          key: const Key('qtyValue'),
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.headlineMedium
                              ?.copyWith(color: cs.onSecondaryContainer),
                        ),
                        Text(
                          v.inStock ? 'in stock · tap to edit' : 'ran out',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: cs.onSecondaryContainer),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (steps)
              IconButton.filled(
                key: const Key('qtyPlus'),
                tooltip: 'Add one',
                iconSize: 28,
                icon: const Icon(Icons.add),
                onPressed: () => actions.adjust(context, v, 1),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _editExpiry(ItemView v) async {
    final messenger = ScaffoldMessenger.of(context);
    final d = await pickExpiryDate(context, initial: v.expiresOn);
    if (d != null) {
      await guarded(messenger, () => _repo.setExpiry(widget.itemId, d));
    }
  }

  Future<void> _editNote(ItemView v) async {
    final messenger = ScaffoldMessenger.of(context);
    final n = await askText(
      context,
      title: 'Note',
      label: 'Note',
      initial: v.item.note ?? '',
      maxLines: 3,
    );
    if (n != null) {
      await guarded(messenger, () => _repo.setNote(widget.itemId, n));
    }
  }

  Widget _facts(ItemView v) {
    final days = v.daysUntilExpiry();
    final note = v.item.note ?? '';
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          ListTile(
            key: const Key('moveItem'),
            leading: const Icon(Icons.place_outlined),
            title: Text(v.locationPath),
            subtitle: const Text('Tap to move'),
            trailing: const Icon(Icons.drive_file_move_outlined),
            onTap: () => ref.read(itemActionsProvider).move(context, v),
          ),
          ListTile(
            key: const Key('editExpiry'),
            leading: const Icon(Icons.event_outlined),
            title: Text(
              v.expiresOn == null
                  ? 'Add an expiry date'
                  : 'Expires ${formatDate(v.expiresOn!)}',
            ),
            subtitle: days == null
                ? null
                : Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: ExpiryChip(days: days),
                  ),
            trailing: v.expiresOn == null
                ? const Icon(Icons.chevron_right)
                : IconButton(
                    tooltip: 'Remove expiry date',
                    icon: const Icon(Icons.clear),
                    onPressed: () => guarded(
                      ScaffoldMessenger.of(context),
                      () => _repo.setExpiry(widget.itemId, null),
                    ),
                  ),
            onTap: () => _editExpiry(v),
          ),
          ListTile(
            key: const Key('editNote'),
            leading: const Icon(Icons.notes_outlined),
            title: Text(note.isEmpty ? 'Add a note' : note),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _editNote(v),
          ),
        ],
      ),
    );
  }

  Widget _history() {
    final cs = Theme.of(context).colorScheme;
    return ref
        .watch(historyProvider(widget.itemId))
        .when(
          loading: () => const LinearProgressIndicator(),
          error: (e, _) => Text(friendlyError(e)),
          data: (list) {
            if (list.isEmpty) return const Text('No history yet.');
            final shown = _allHistory ? list : list.take(_historyPreview);
            return Card(
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  for (final h in shown)
                    ListTile(
                      dense: true,
                      leading: Icon(
                        h.adjustment.delta >= 0
                            ? Icons.add_circle_outline
                            : Icons.remove_circle_outline,
                        color: h.adjustment.delta >= 0
                            ? cs.primary
                            : cs.onSurfaceVariant,
                      ),
                      title: Text(
                        '${h.adjustment.delta >= 0 ? '+' : '−'}'
                        '${qtyText(h.adjustment.delta.abs())}'
                        '${h.username == null ? '' : ' by ${h.username}'}',
                      ),
                      trailing: Text(
                        DateFormat.yMMMd().add_Hm().format(
                          h.adjustment.at.toLocal(),
                        ),
                      ),
                    ),
                  if (!_allHistory && list.length > _historyPreview)
                    TextButton(
                      onPressed: () => setState(() => _allHistory = true),
                      child: Text('Show all ${list.length}'),
                    ),
                ],
              ),
            );
          },
        );
  }
}
