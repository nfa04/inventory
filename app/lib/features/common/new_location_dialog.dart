// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../data/db/database.dart';
import '../locations/location_providers.dart';
import 'errors.dart';

/// Creates a location (optionally inside another one) and returns it.
Future<Location?> showNewLocationDialog(
  BuildContext context, {
  String initialName = '',
  String? parentId,
}) {
  return showDialog<Location>(
    context: context,
    builder: (_) =>
        _NewLocationDialog(initialName: initialName, parentId: parentId),
  );
}

class _NewLocationDialog extends ConsumerStatefulWidget {
  const _NewLocationDialog({required this.initialName, this.parentId});
  final String initialName;
  final String? parentId;
  @override
  ConsumerState<_NewLocationDialog> createState() => _NewLocationState();
}

class _NewLocationState extends ConsumerState<_NewLocationDialog> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.initialName);
  late String? _parent = widget.parentId;
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() => _busy = true);
    try {
      final repo = ref.read(locationRepoProvider);
      final id = await repo.create(_name.text, _parent);
      final created = await repo.getById(id);
      if (mounted) Navigator.pop(context, created);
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
    final nodes = (ref.watch(locationTreeProvider).value ?? const []).allNodes;
    return AlertDialog(
      title: const Text('New location'),
      scrollable: true,
      content: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              key: const Key('newLocationName'),
              controller: _name,
              autofocus: true,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                labelText: 'Name',
                hintText: 'Pantry, shelf 2, blue box…',
                errorText: _error,
              ),
              validator: (v) =>
                  (v ?? '').trim().isEmpty ? 'Enter a name' : null,
              onFieldSubmitted: (_) => _save(),
            ),
            if (nodes.isNotEmpty) ...[
              const SizedBox(height: 16),
              DropdownButtonFormField<String?>(
                key: ValueKey('parent-${nodes.length}'),
                initialValue: nodes.any((n) => n.location.id == _parent)
                    ? _parent
                    : null,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Inside'),
                items: [
                  const DropdownMenuItem(child: Text('Nothing (top level)')),
                  for (final n in nodes)
                    DropdownMenuItem(
                      value: n.location.id,
                      child: Text(n.path, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: (v) => _parent = v,
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('newLocationSave'),
          onPressed: _busy ? null : _save,
          child: const Text('Create'),
        ),
      ],
    );
  }
}
