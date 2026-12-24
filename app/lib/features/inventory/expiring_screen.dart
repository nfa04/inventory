// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repos/item_repo.dart';
import '../common/app_bar_actions.dart';
import '../common/dialogs.dart';
import '../common/empty_state.dart';
import '../common/errors.dart';
import '../common/item_actions.dart';
import '../common/item_row.dart';
import 'inventory_providers.dart';

class ExpiringScreen extends ConsumerWidget {
  const ExpiringScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(expiringItemsProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Expiring soon'),
        actions: appBarActions(context),
      ),
      body: async.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text(friendlyError(e))),
        data: (items) => ExpiringList(items: items),
      ),
    );
  }
}

/// Items expiring within 7 days, plus expired ones, grouped by urgency.
class ExpiringList extends StatelessWidget {
  const ExpiringList({super.key, required this.items, this.today});
  final List<ItemView> items;
  final DateTime? today;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      return const EmptyState(
        icon: Icons.check_circle_outline,
        title: 'Nothing expires in the next 7 days',
      );
    }
    final sections = <(String, List<ItemView>)>[
      (
        'Expired',
        [
          for (final v in items)
            if ((v.daysUntilExpiry(today) ?? 99) < 0) v,
        ],
      ),
      (
        'Next 3 days',
        [
          for (final v in items)
            if ((v.daysUntilExpiry(today) ?? 99) >= 0 &&
                (v.daysUntilExpiry(today) ?? 99) <= 3)
              v,
        ],
      ),
      (
        'This week',
        [
          for (final v in items)
            if ((v.daysUntilExpiry(today) ?? 99) > 3) v,
        ],
      ),
    ].where((s) => s.$2.isNotEmpty).toList();

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        for (final s in sections) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
            child: Text(
              '${s.$1} (${s.$2.length})',
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          LayoutBuilder(
            builder: (context, c) {
              final cols = (c.maxWidth / 460).floor().clamp(1, 3);
              final w = (c.maxWidth - (cols - 1) * 8) / cols;
              return Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final v in s.$2)
                    SizedBox(
                      width: w,
                      child: _ExpiringRow(view: v, today: today),
                    ),
                ],
              );
            },
          ),
        ],
      ],
    );
  }
}

class _ExpiringRow extends ConsumerWidget {
  const _ExpiringRow({required this.view, this.today});
  final ItemView view;
  final DateTime? today;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final actions = ref.read(itemActionsProvider);
    final measured = isMeasuredUnit(view.item.unit);
    return ItemRow(
      view: view,
      today: today,
      actions: [
        IconButton(
          tooltip: 'Move ${view.product.name}',
          onPressed: () => actions.move(context, view),
          icon: const Icon(Icons.drive_file_move_outlined),
        ),
        const SizedBox(width: 4),
        FilledButton.tonalIcon(
          key: ValueKey('used-${view.item.id}'),
          onPressed: () => measured
              ? actions.setQuantity(context, view)
              : actions.adjust(context, view, -1),
          icon: const Icon(Icons.check),
          label: Text(measured ? 'Update amount' : 'Used one'),
        ),
      ],
    );
  }
}
