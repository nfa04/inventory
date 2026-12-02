// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../data/repos/item_repo.dart';
import '../common/expiry.dart';
import '../common/product_image.dart';
import 'inventory_screen.dart' show qtyText;

/// Compact card for the expiring list: urgency chip is the main signal.
class ItemCardForExpiry extends StatelessWidget {
  const ItemCardForExpiry({super.key, required this.view, this.today});
  final ItemView view;
  final DateTime? today;

  @override
  Widget build(BuildContext context) {
    final days = view.daysUntilExpiry(today);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => context.push('/item/${view.item.id}'),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              ProductImage(url: view.product.imageUrl, size: 48),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${view.product.name}  ×${qtyText(view.quantity, view.item.unit)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    Text(
                      view.locationPath,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              if (days != null) ExpiryChip(days: days),
            ],
          ),
        ),
      ),
    );
  }
}
