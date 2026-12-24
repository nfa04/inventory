// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../data/repos/item_repo.dart';
import 'dialogs.dart';
import 'expiry.dart';
import 'item_actions.dart';
import 'product_image.dart';

/// The one way an item is shown in lists: image, name, place, expiry and
/// either − / + buttons or, when [actions] is given, those buttons below.
class ItemRow extends ConsumerWidget {
  const ItemRow({
    super.key,
    required this.view,
    this.showLocation = true,
    this.showProduct = true,
    this.selected = false,
    this.onTap,
    this.today,
    this.actions,
  });
  final ItemView view;
  final bool showLocation;

  /// False inside a product group, where the name is already the heading.
  final bool showProduct;
  final bool selected;

  /// Defaults to opening the item.
  final VoidCallback? onTap;
  final DateTime? today;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final days = view.daysUntilExpiry(today);
    final brand = view.product.brand ?? '';
    final muted = tt.bodySmall?.copyWith(color: cs.onSurfaceVariant);
    final details = [
      // Place first: when space is short the brand is cut off, not the shelf.
      if (showLocation) view.locationPath,
      if (showProduct && brand.isNotEmpty) brand,
    ].join(' · ');

    return Card(
      clipBehavior: Clip.antiAlias,
      color: selected ? cs.secondaryContainer : null,
      child: InkWell(
        onTap: onTap ?? () => context.push('/item/${view.item.id}'),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (showProduct) ...[
                    ProductImage(url: view.product.imageUrl, size: 48),
                    const SizedBox(width: 12),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (showProduct)
                          Text(
                            view.product.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: tt.titleMedium,
                          ),
                        if (details.isNotEmpty)
                          Text(
                            details,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: muted,
                          ),
                        if (days != null) ...[
                          const SizedBox(height: 4),
                          ExpiryChip(days: days),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 4),
                  if (actions == null)
                    QuantityStepper(view: view)
                  else
                    Padding(
                      padding: const EdgeInsets.only(right: 12),
                      child: Text(
                        '×${qtyText(view.quantity, view.item.unit)}',
                        style: tt.titleMedium,
                      ),
                    ),
                ],
              ),
              if (actions != null)
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: Wrap(spacing: 4, children: actions!),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "− 3 +" acting directly on an item. Weighed or measured stock (1500 g) has
/// no sensible step, so its amount is tapped to enter the new one instead.
class QuantityStepper extends ConsumerWidget {
  const QuantityStepper({super.key, required this.view});
  final ItemView view;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = view.item.id;
    final actions = ref.read(itemActionsProvider);
    if (isMeasuredUnit(view.item.unit)) {
      return TextButton.icon(
        key: ValueKey('amount-$id'),
        onPressed: () => actions.setQuantity(context, view),
        iconAlignment: IconAlignment.end,
        icon: const Icon(Icons.edit_outlined, size: 16),
        label: Text(qtyText(view.quantity, view.item.unit)),
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          key: ValueKey('minus-$id'),
          tooltip: 'Remove one ${view.product.name}',
          icon: const Icon(Icons.remove),
          onPressed: view.inStock
              ? () => actions.adjust(context, view, -1)
              : null,
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 24, maxWidth: 72),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              qtyText(view.quantity, view.item.unit),
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                color: view.inStock
                    ? null
                    : Theme.of(context).colorScheme.outline,
              ),
            ),
          ),
        ),
        IconButton(
          key: ValueKey('plus-$id'),
          tooltip: 'Add one ${view.product.name}',
          icon: const Icon(Icons.add),
          onPressed: () => actions.adjust(context, view, 1),
        ),
      ],
    );
  }
}
