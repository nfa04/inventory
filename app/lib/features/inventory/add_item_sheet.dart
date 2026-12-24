// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/prefs.dart';
import '../../core/providers.dart';
import '../../core/wire.dart';
import '../../data/db/database.dart';
import '../common/dialogs.dart';
import '../common/errors.dart';
import '../common/expiry.dart';
import '../common/item_actions.dart';
import '../common/location_picker.dart';
import '../common/product_image.dart';

const productUnits = ['pcs', 'g', 'kg', 'ml', 'l', 'pack'];

/// Adds an item without a barcode. [location] preselects where it goes.
Future<void> showAddItemSheet(BuildContext context, {Location? location}) {
  final messenger = ScaffoldMessenger.of(context);
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (_) => _AddItemSheet(messenger: messenger, location: location),
  );
}

final _productsProvider = StreamProvider.autoDispose<List<Product>>(
  (ref) => ref.watch(productRepoProvider).watchAll(),
);

class _AddItemSheet extends ConsumerStatefulWidget {
  const _AddItemSheet({required this.messenger, this.location});
  final ScaffoldMessengerState messenger;
  final Location? location;
  @override
  ConsumerState<_AddItemSheet> createState() => _AddItemSheetState();
}

class _AddItemSheetState extends ConsumerState<_AddItemSheet> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _qty = TextEditingController(text: '1');
  Product? _product;
  late Location? _location = widget.location;
  String _path = '';
  String _unit = 'pcs';
  DateTime? _expires;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _initLocation();
  }

  /// Starts with the given location, else the one used last.
  Future<void> _initLocation() async {
    final repo = ref.read(locationRepoProvider);
    final lastId = ref.read(uiPrefsProvider).lastLocationId;
    final l = _location ?? (lastId == null ? null : await repo.getById(lastId));
    if (l != null && l.deletedAt == null) await _setLocation(l);
  }

  Future<void> _setLocation(Location l) async {
    final path = await ref.read(locationRepoProvider).pathOf(l.id);
    if (!mounted) return;
    setState(() {
      _location = l;
      _path = path;
      _error = null;
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _qty.dispose();
    super.dispose();
  }

  void _select(Product p) => setState(() {
    _product = p;
    _name.text = p.name;
    _unit = p.defaultUnit;
  });

  Future<void> _pickLocation() async {
    final pick = await showLocationPicker(
      context,
      title: 'Where are you putting it?',
    );
    if (pick?.location != null) await _setLocation(pick!.location!);
  }

  Future<void> _save(List<Product> products) async {
    if (_busy || !_form.currentState!.validate()) return;
    final loc = _location;
    if (loc == null) {
      setState(() => _error = 'Choose a location first.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final items = ref.read(itemRepoProvider);
      final name = _name.text.trim();
      // Typing the full name of a known product means that product, unless
      // several (e.g. two brands) share the name: then one must be picked.
      final named = _product != null
          ? [_product!]
          : products
                .where((p) => p.name.toLowerCase() == name.toLowerCase())
                .toList();
      if (named.length > 1) {
        setState(() {
          _busy = false;
          _error = 'There are several products called "$name". Pick one above.';
        });
        return;
      }
      var product = named.firstOrNull;
      final known = product;
      if (known != null) {
        // The amount is added to matching stock, so units must agree.
        final exp = _expires == null ? null : fmtDate(_expires!);
        final here = await items
            .watchItems(locationId: loc.id, includeOutOfStock: true)
            .first;
        final same = here.firstWhereOrNull(
          (v) =>
              v.product.id == known.id &&
              v.item.locationId == loc.id &&
              v.item.expiresOn == exp,
        );
        if (same != null && same.item.unit != _unit) {
          if (!mounted) return;
          setState(() {
            _busy = false;
            _error =
                '${known.name} is counted in ${same.item.unit} here. '
                'Enter the amount in ${same.item.unit}.';
            _unit = same.item.unit;
          });
          return;
        }
      }
      product ??= await ref
          .read(productRepoProvider)
          .create(name: name, defaultUnit: _unit);
      final qty = parseQty(_qty.text)!;
      final token = await items.addOne(
        product.id,
        loc.id,
        qty: qty,
        unit: _unit,
        expiresOn: _expires,
      );
      final prefs = ref.read(uiPrefsProvider);
      await prefs.pushRecentLocation(loc.id);
      if (!mounted) return;
      ref
          .read(itemActionsProvider)
          .showUndo(
            widget.messenger,
            '+${qtyText(qty, _unit)} ${product.name} in ${loc.name}',
            token,
          );
      Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = friendlyError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final products = ref.watch(_productsProvider).value ?? const <Product>[];
    final q = _name.text.trim().toLowerCase();
    final suggestions = _product != null || q.isEmpty
        ? const <Product>[]
        : products
              .where(
                (p) =>
                    p.name.toLowerCase().contains(q) ||
                    (p.brand ?? '').toLowerCase().contains(q),
              )
              .take(4)
              .toList();

    return Padding(
      padding: EdgeInsets.fromLTRB(24, 0, 24, 24 + sheetBottom(context)),
      child: SingleChildScrollView(
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Add item', style: tt.titleLarge),
              const SizedBox(height: 16),
              TextFormField(
                key: const Key('addItemName'),
                controller: _name,
                autofocus: true,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(
                  labelText: 'What is it?',
                  helperText: _product == null
                      ? null
                      : (_product!.brand ?? '').isEmpty
                      ? 'Known product'
                      : 'Known product · ${_product!.brand}',
                ),
                onChanged: (_) => setState(() => _product = null),
                validator: (v) =>
                    (v ?? '').trim().isEmpty ? 'Enter a name' : null,
              ),
              for (final p in suggestions)
                ListTile(
                  key: ValueKey('suggest-${p.id}'),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  dense: true,
                  leading: ProductImage(
                    name: p.name,
                    url: p.imageUrl,
                    size: 36,
                    radius: 8,
                  ),
                  title: Text(p.name),
                  subtitle: (p.brand ?? '').isEmpty ? null : Text(p.brand!),
                  onTap: () => _select(p),
                ),
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TextFormField(
                      key: const Key('addItemQty'),
                      controller: _qty,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(labelText: 'Quantity'),
                      validator: (v) => (parseQty(v ?? '') ?? 0) <= 0
                          ? 'Enter a number above 0'
                          : null,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: UnitField(
                      unit: _unit,
                      onChanged: (u) => setState(() => _unit = u),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              ListTile(
                key: const Key('addItemLocation'),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(color: cs.outline),
                ),
                leading: const Icon(Icons.place_outlined),
                title: Text(_location == null ? 'Choose a location' : _path),
                trailing: const Icon(Icons.chevron_right),
                onTap: _pickLocation,
              ),
              const SizedBox(height: 16),
              Text('Expires (optional)', style: tt.labelLarge),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final (label, date) in expiryPresets(DateTime.now()))
                    ChoiceChip(
                      label: Text(label),
                      selected: _expires == date,
                      onSelected: (on) =>
                          setState(() => _expires = on ? date : null),
                    ),
                  ActionChip(
                    avatar: const Icon(Icons.calendar_month, size: 18),
                    label: Text(
                      _expires == null ? 'Pick date…' : formatDate(_expires!),
                    ),
                    onPressed: () async {
                      final d = await pickExpiryDate(
                        context,
                        initial: _expires,
                      );
                      if (d != null && mounted) setState(() => _expires = d);
                    },
                  ),
                ],
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  key: const Key('addItemError'),
                  style: TextStyle(color: cs.error),
                ),
              ],
              const SizedBox(height: 20),
              FilledButton(
                key: const Key('addItemSave'),
                onPressed: _busy ? null : () => _save(products),
                child: const Text('Add'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Unit dropdown; keeps units set elsewhere that are not in our list.
class UnitField extends StatelessWidget {
  const UnitField({super.key, required this.unit, required this.onChanged});
  final String unit;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return DropdownButtonFormField<String>(
      key: ValueKey('unit-$unit'),
      initialValue: unit,
      isExpanded: true,
      decoration: const InputDecoration(labelText: 'Unit'),
      items: [
        for (final u in {...productUnits, unit})
          DropdownMenuItem(value: u, child: Text(u)),
      ],
      onChanged: (v) {
        if (v != null) onChanged(v);
      },
    );
  }
}
