// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';

import '../../core/models.dart';
import '../common/expiry.dart';
import '../common/product_image.dart';
import '../inventory/item_detail_screen.dart' show offAttribution;

/// Result of the expiry sheet. [date] null = skip.
class ExpiryChoice {
  const ExpiryChoice(this.date);
  final DateTime? date;
}

/// "+3d / +1w / +1m / +6m / custom / skip". Dismissing counts as skip.
Future<ExpiryChoice> showExpirySheet(
  BuildContext context, {
  required String productName,
  DateTime? today,
}) async {
  final r = await showModalBottomSheet<ExpiryChoice>(
    context: context,
    showDragHandle: true,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (ctx) => _ExpirySheet(productName: productName, today: today),
  );
  return r ?? const ExpiryChoice(null);
}

class _ExpirySheet extends StatelessWidget {
  const _ExpirySheet({required this.productName, this.today});
  final String productName;
  final DateTime? today;

  @override
  Widget build(BuildContext context) {
    final now = today ?? DateTime.now();
    Widget chip(String label, DateTime d) => ActionChip(
      label: Text(label),
      onPressed: () => Navigator.pop(context, ExpiryChoice(d)),
    );
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Expiry date', style: Theme.of(context).textTheme.titleLarge),
            Text(
              productName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                chip('+3 days', addDays(now, 3)),
                chip('+1 week', addDays(now, 7)),
                chip('+1 month', addMonths(now, 1)),
                chip('+6 months', addMonths(now, 6)),
                ActionChip(
                  avatar: const Icon(Icons.calendar_month, size: 18),
                  label: const Text('Custom…'),
                  onPressed: () async {
                    final d = await showDatePicker(
                      context: context,
                      initialDate: addDays(now, 7),
                      firstDate: DateTime(now.year - 1),
                      lastDate: DateTime(now.year + 15),
                    );
                    if (d != null && context.mounted) {
                      Navigator.pop(context, ExpiryChoice(d));
                    }
                  },
                ),
              ],
            ),
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                key: const Key('skipExpiry'),
                onPressed: () =>
                    Navigator.pop(context, const ExpiryChoice(null)),
                child: const Text('Skip'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class QuickAddResult {
  const QuickAddResult({
    required this.name,
    this.brand,
    this.imageUrl,
    this.unit = 'pcs',
    this.fromOff = false,
  });
  final String name;
  final String? brand;
  final String? imageUrl;
  final String unit;
  final bool fromOff;
}

const productUnits = ['pcs', 'g', 'kg', 'ml', 'l', 'pack'];

/// Quick-add for an unknown barcode, prefilled from [lookup] when present.
Future<QuickAddResult?> showQuickAddSheet(
  BuildContext context, {
  required String barcode,
  ProductLookupData? lookup,
}) {
  return showModalBottomSheet<QuickAddResult>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (_) => _QuickAddSheet(barcode: barcode, lookup: lookup),
  );
}

class _QuickAddSheet extends StatefulWidget {
  const _QuickAddSheet({required this.barcode, this.lookup});
  final String barcode;
  final ProductLookupData? lookup;
  @override
  State<_QuickAddSheet> createState() => _QuickAddSheetState();
}

class _QuickAddSheetState extends State<_QuickAddSheet> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.lookup?.name ?? '');
  late final _brand = TextEditingController(text: widget.lookup?.brand ?? '');
  late String _unit = productUnits.contains(widget.lookup?.defaultUnit)
      ? widget.lookup!.defaultUnit
      : 'pcs';

  @override
  void dispose() {
    _name.dispose();
    _brand.dispose();
    super.dispose();
  }

  QuickAddResult _result(String name) => QuickAddResult(
    name: name,
    brand: _brand.text.trim().isEmpty ? null : _brand.text.trim(),
    imageUrl: widget.lookup?.imageUrl,
    unit: _unit,
    fromOff: widget.lookup?.source == 'off',
  );

  @override
  Widget build(BuildContext context) {
    final l = widget.lookup;
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        24,
        0,
        24,
        24 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SingleChildScrollView(
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (l?.imageUrl != null) ...[
                    ProductImage(url: l!.imageUrl, size: 72, radius: 14),
                    const SizedBox(width: 16),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l == null ? 'New product' : 'Product found',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        Text(
                          widget.barcode,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        if (l == null)
                          Text(
                            'Not found (or offline). Give it a name.',
                            style: TextStyle(color: cs.onSurfaceVariant),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              TextFormField(
                key: const Key('quickAddName'),
                controller: _name,
                autofocus: l == null,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(labelText: 'Name'),
                validator: (v) =>
                    (v ?? '').trim().isEmpty ? 'Enter a name' : null,
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: _brand,
                      decoration: const InputDecoration(labelText: 'Brand'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  SizedBox(
                    width: 110,
                    child: DropdownButtonFormField<String>(
                      initialValue: _unit,
                      decoration: const InputDecoration(labelText: 'Unit'),
                      items: [
                        for (final u in productUnits)
                          DropdownMenuItem(value: u, child: Text(u)),
                      ],
                      onChanged: (v) => setState(() => _unit = v ?? 'pcs'),
                    ),
                  ),
                ],
              ),
              if (l?.source == 'off') ...[
                const SizedBox(height: 8),
                Text(
                  offAttribution,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: cs.onSurfaceVariant),
                ),
              ],
              const SizedBox(height: 16),
              Row(
                children: [
                  TextButton(
                    key: const Key('quickAddUnknown'),
                    onPressed: () => Navigator.pop(
                      context,
                      _result('Unknown ${widget.barcode}'),
                    ),
                    child: const Text('Add as "Unknown"'),
                  ),
                  const Spacer(),
                  FilledButton(
                    key: const Key('quickAddConfirm'),
                    onPressed: () {
                      if (_form.currentState!.validate()) {
                        Navigator.pop(context, _result(_name.text.trim()));
                      }
                    },
                    child: const Text('Add'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
