// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../data/repos/item_repo.dart';
import '../common/dialogs.dart';
import '../common/errors.dart';
import 'add_item_sheet.dart' show UnitField;

/// Edits the product's name and brand, and this item's unit.
Future<void> showEditProductSheet(BuildContext context, ItemView view) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (_) => _EditProductSheet(view: view),
  );
}

class _EditProductSheet extends ConsumerStatefulWidget {
  const _EditProductSheet({required this.view});
  final ItemView view;
  @override
  ConsumerState<_EditProductSheet> createState() => _EditProductState();
}

class _EditProductState extends ConsumerState<_EditProductSheet> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.view.product.name);
  late final _brand = TextEditingController(text: widget.view.product.brand);
  late String _unit = widget.view.item.unit;
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    _brand.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() => _busy = true);
    final v = widget.view;
    final name = _name.text.trim();
    final brand = _brand.text.trim();
    try {
      if (name != v.product.name || brand != (v.product.brand ?? '')) {
        await ref
            .read(productRepoProvider)
            .update(
              v.product.id,
              name: name,
              brand: brand.isEmpty ? null : brand,
              clearBrand: brand.isEmpty,
            );
      }
      if (_unit != v.item.unit) {
        await ref.read(itemRepoProvider).setUnit(v.item.id, _unit);
      }
      if (mounted) Navigator.pop(context);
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
    return Padding(
      padding: EdgeInsets.fromLTRB(24, 0, 24, 24 + sheetBottom(context)),
      child: SingleChildScrollView(
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Edit product', style: tt.titleLarge),
              const SizedBox(height: 4),
              Text(
                'Name and brand change everywhere this product is stored.',
                style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
              ),
              const SizedBox(height: 16),
              TextFormField(
                key: const Key('editName'),
                controller: _name,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(labelText: 'Name'),
                validator: (v) =>
                    (v ?? '').trim().isEmpty ? 'Enter a name' : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                key: const Key('editBrand'),
                controller: _brand,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Brand'),
              ),
              const SizedBox(height: 12),
              UnitField(
                unit: _unit,
                onChanged: (u) => setState(() => _unit = u),
              ),
              const SizedBox(height: 4),
              Text(
                'The unit applies to this item only. The number stays the same.',
                style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!, style: TextStyle(color: cs.error)),
              ],
              const SizedBox(height: 20),
              FilledButton(
                key: const Key('editSave'),
                onPressed: _busy ? null : _save,
                child: const Text('Save'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
