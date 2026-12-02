// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/providers.dart';
import '../../data/repos/item_repo.dart';
import '../common/errors.dart';
import '../common/expiry.dart';
import '../common/location_picker.dart';
import '../common/product_image.dart';
import 'inventory_providers.dart';
import 'inventory_screen.dart' show qtyText;

const offAttribution = 'Product data © Open Food Facts contributors, ODbL';

class ItemDetailScreen extends StatelessWidget {
  const ItemDetailScreen({super.key, required this.itemId});
  final String itemId;
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Item')),
      body: ItemDetailView(itemId: itemId),
    );
  }
}

/// Item details + actions. [embedded] is the right-hand pane on wide layouts.
class ItemDetailView extends ConsumerWidget {
  const ItemDetailView({
    super.key,
    required this.itemId,
    this.embedded = false,
  });
  final String itemId;
  final bool embedded;

  Future<void> _run(BuildContext context, Future<void> Function() f) async {
    try {
      await f();
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(friendlyError(e))));
      }
    }
  }

  void _undoSnack(
    BuildContext context,
    WidgetRef ref,
    String text,
    UndoToken token,
  ) {
    final m = ScaffoldMessenger.of(context);
    m.clearSnackBars();
    m.showSnackBar(
      SnackBar(
        content: Text(text),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () => ref.read(itemRepoProvider).undo(token),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(itemViewProvider(itemId));
    return async.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(child: Text(friendlyError(e))),
      data: (v) {
        if (v == null) {
          return const Center(child: Text('This item no longer exists.'));
        }
        return _body(context, ref, v);
      },
    );
  }

  Widget _body(BuildContext context, WidgetRef ref, ItemView v) {
    final repo = ref.read(itemRepoProvider);
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final days = v.daysUntilExpiry();
    final history = ref.watch(historyProvider(itemId));

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ProductImage(url: v.product.imageUrl, size: 96, radius: 16),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(v.product.name, style: tt.headlineSmall),
                      if ((v.product.brand ?? '').isNotEmpty)
                        Text(v.product.brand!, style: tt.titleSmall),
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
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('Quantity', style: tt.titleMedium),
                    Row(
                      children: [
                        IconButton.filledTonal(
                          key: const Key('qtyMinus'),
                          tooltip: 'Remove one',
                          icon: const Icon(Icons.remove),
                          onPressed: v.item.quantity <= 0
                              ? null
                              : () => _run(context, () async {
                                  final t = await repo.adjust(itemId, -1);
                                  if (context.mounted) {
                                    _undoSnack(
                                      context,
                                      ref,
                                      '−1 ${v.product.name}',
                                      t,
                                    );
                                  }
                                }),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Text(
                            qtyText(v.quantity, v.item.unit),
                            key: const Key('qtyValue'),
                            style: tt.headlineMedium,
                          ),
                        ),
                        IconButton.filled(
                          key: const Key('qtyPlus'),
                          tooltip: 'Add one',
                          icon: const Icon(Icons.add),
                          onPressed: () => _run(context, () async {
                            final t = await repo.adjust(itemId, 1);
                            if (context.mounted) {
                              _undoSnack(
                                context,
                                ref,
                                '+1 ${v.product.name}',
                                t,
                              );
                            }
                          }),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Card(
              child: Column(
                children: [
                  ListTile(
                    leading: const Icon(Icons.place_outlined),
                    title: const Text('Location'),
                    subtitle: Text(v.locationPath),
                    trailing: FilledButton.tonalIcon(
                      icon: const Icon(Icons.drive_file_move_outlined),
                      label: const Text('Move'),
                      onPressed: () => _move(context, ref, v),
                    ),
                  ),
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.event_outlined),
                    title: const Text('Expires'),
                    subtitle: Text(
                      v.expiresOn == null
                          ? 'No expiry date'
                          : formatDate(v.expiresOn!),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (days != null) ExpiryChip(days: days),
                        if (v.expiresOn != null)
                          IconButton(
                            tooltip: 'Clear expiry',
                            icon: const Icon(Icons.clear),
                            onPressed: () => _run(
                              context,
                              () => repo.setExpiry(itemId, null),
                            ),
                          ),
                        IconButton(
                          tooltip: 'Edit expiry',
                          icon: const Icon(Icons.edit_calendar_outlined),
                          onPressed: () async {
                            final now = DateTime.now();
                            final d = await showDatePicker(
                              context: context,
                              initialDate: v.expiresOn ?? addDays(now, 7),
                              firstDate: DateTime(now.year - 1),
                              lastDate: DateTime(now.year + 15),
                            );
                            if (d != null && context.mounted) {
                              await _run(
                                context,
                                () => repo.setExpiry(itemId, d),
                              );
                            }
                          },
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.notes_outlined),
                    title: const Text('Note'),
                    subtitle: Text(
                      (v.item.note ?? '').isEmpty ? 'No note' : v.item.note!,
                    ),
                    trailing: IconButton(
                      tooltip: 'Edit note',
                      icon: const Icon(Icons.edit_outlined),
                      onPressed: () async {
                        final n = await _askText(
                          context,
                          'Note',
                          initial: v.item.note ?? '',
                          maxLines: 3,
                        );
                        if (n != null && context.mounted) {
                          await _run(context, () => repo.setNote(itemId, n));
                        }
                      },
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            Text('History', style: tt.titleMedium),
            const SizedBox(height: 8),
            history.when(
              loading: () => const LinearProgressIndicator(),
              error: (e, _) => Text(friendlyError(e)),
              data: (list) => list.isEmpty
                  ? const Text('No history yet.')
                  : Card(
                      child: Column(
                        children: [
                          for (final h in list)
                            ListTile(
                              dense: true,
                              leading: CircleAvatar(
                                radius: 16,
                                backgroundColor: h.adjustment.delta >= 0
                                    ? cs.primaryContainer
                                    : cs.errorContainer,
                                child: Icon(
                                  h.adjustment.delta >= 0
                                      ? Icons.add
                                      : Icons.remove,
                                  size: 16,
                                ),
                              ),
                              title: Text(
                                '${h.adjustment.delta >= 0 ? '+' : '−'}'
                                '${qtyText(h.adjustment.delta.abs())}'
                                '${h.username == null ? '' : ' by ${h.username}'}',
                              ),
                              subtitle: Text(
                                DateFormat.yMMMd().add_Hm().format(
                                  h.adjustment.at.toLocal(),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
            ),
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
            const SizedBox(height: 24),
            if (!embedded)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => context.go('/inventory'),
                  icon: const Icon(Icons.inventory_2_outlined),
                  label: const Text('Back to inventory'),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _move(BuildContext context, WidgetRef ref, ItemView v) async {
    final pick = await showLocationPicker(
      context,
      title: 'Move to…',
      excludeIds: {v.item.locationId},
    );
    final target = pick?.location;
    if (target == null || !context.mounted) return;
    double? qty;
    if (v.quantity > 1) {
      qty = await _askQuantity(context, v.quantity);
      if (qty == null) return;
    }
    if (!context.mounted) return;
    await _run(context, () async {
      final t = await ref
          .read(itemRepoProvider)
          .moveItem(v.item.id, target.id, qty: qty);
      if (context.mounted) {
        _undoSnack(
          context,
          ref,
          'Moved ${v.product.name} to ${target.name}',
          t,
        );
      }
    });
  }

  Future<double?> _askQuantity(BuildContext context, double max) {
    final c = TextEditingController(text: qtyText(max));
    return showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('How many to move?'),
        content: TextField(
          controller: c,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(helperText: 'Up to ${qtyText(max)}'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final n = double.tryParse(c.text.replaceAll(',', '.'));
              if (n != null && n > 0 && n <= max) Navigator.pop(ctx, n);
            },
            child: const Text('Move'),
          ),
        ],
      ),
    );
  }
}

Future<String?> _askText(
  BuildContext context,
  String title, {
  String initial = '',
  int maxLines = 1,
}) {
  final c = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(controller: c, autofocus: true, maxLines: maxLines),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, c.text),
          child: const Text('Save'),
        ),
      ],
    ),
  );
}
