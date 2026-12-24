// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../data/repos/location_repo.dart';
import '../common/dialogs.dart';
import '../common/item_actions.dart' show guarded;
import '../common/location_picker.dart';
import '../scan/code_scanner.dart';
import 'label_dialog.dart';
import 'label_pdf.dart';
import 'label_service.dart';

/// Everything that can be done to one location, with its dialogs.
class LocationActions {
  LocationActions(this._repo);
  final LocationRepo _repo;

  Future<void> rename(BuildContext context, LocationNode n) async {
    final messenger = ScaffoldMessenger.of(context);
    final name = await askText(
      context,
      title: 'Rename location',
      label: 'Name',
      initial: n.location.name,
      required: true,
    );
    if (name == null) return;
    await guarded(messenger, () => _repo.rename(n.location.id, name));
  }

  Future<void> move(BuildContext context, LocationNode n) async {
    final messenger = ScaffoldMessenger.of(context);
    final pick = await showLocationPicker(
      context,
      title: 'Move "${n.location.name}" into…',
      excludeIds: {n.location.id},
      allowTopLevel: true,
    );
    if (pick == null) return;
    await guarded(
      messenger,
      () => _repo.move(n.location.id, pick.location?.id),
    );
  }

  /// Returns true once the location is deleted.
  Future<bool> delete(BuildContext context, LocationNode n) async {
    final messenger = ScaffoldMessenger.of(context);
    final ok = await confirmDelete(
      context,
      title: 'Delete "${n.location.name}"?',
      message:
          'Only empty locations can be deleted. This applies to all devices.',
    );
    if (!ok) return false;
    var deleted = false;
    await guarded(messenger, () async {
      await _repo.delete(n.location.id);
      deleted = true;
    });
    return deleted;
  }

  Future<void> assignCode(BuildContext context, LocationNode n) async {
    final messenger = ScaffoldMessenger.of(context);
    final code = await showDialog<String>(
      context: context,
      builder: (_) => _AssignCodeDialog(current: n.location.code),
    );
    if (code == null) return;
    await guarded(messenger, () async {
      await _repo.assignCode(n.location.id, code);
      messenger.showSnackBar(
        SnackBar(
          content: Text(code.isEmpty ? 'Code removed' : 'Code assigned: $code'),
        ),
      );
    });
  }

  Future<void> showLabel(BuildContext context, LocationNode n) async {
    await guarded(ScaffoldMessenger.of(context), () async {
      final code = await ensureLocationCode(_repo, n.location);
      if (!context.mounted) return;
      await showLabelDialog(
        context,
        LabelData(name: n.location.name, path: n.path, code: code),
      );
    });
  }
}

final locationActionsProvider = Provider<LocationActions>(
  (ref) => LocationActions(ref.watch(locationRepoProvider)),
);

/// Type or scan an existing sticker's code. Returns '' to clear the code.
class _AssignCodeDialog extends StatefulWidget {
  const _AssignCodeDialog({this.current});
  final String? current;
  @override
  State<_AssignCodeDialog> createState() => _AssignCodeDialogState();
}

class _AssignCodeDialogState extends State<_AssignCodeDialog> {
  late final _c = TextEditingController(text: widget.current ?? '');

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Future<void> _scan() async {
    final code = await showModalBottomSheet<String>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => SizedBox(
        height: MediaQuery.sizeOf(ctx).height * 0.7,
        child: Column(
          children: [
            ListTile(
              title: const Text('Scan the sticker'),
              trailing: IconButton(
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.pop(ctx),
              ),
            ),
            Expanded(child: CodeScanner(onCode: (c) => Navigator.pop(ctx, c))),
          ],
        ),
      ),
    );
    if (code != null) setState(() => _c.text = code);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Assign code'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'Scan or type the code of a barcode/QR sticker you already '
            'have. Scanning it later selects this location.',
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('assignCodeField'),
            controller: _c,
            autofocus: true,
            onSubmitted: (v) => Navigator.pop(context, v.trim()),
            decoration: InputDecoration(
              labelText: 'Code',
              suffixIcon: IconButton(
                tooltip: 'Scan',
                icon: const Icon(Icons.qr_code_scanner),
                onPressed: _scan,
              ),
            ),
          ),
        ],
      ),
      actions: [
        if (widget.current != null)
          TextButton(
            onPressed: () => Navigator.pop(context, ''),
            child: const Text('Remove code'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _c.text.trim()),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
