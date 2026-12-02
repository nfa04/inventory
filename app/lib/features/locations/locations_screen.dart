// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/providers.dart';
import '../../data/repos/location_repo.dart';
import '../common/errors.dart';
import '../common/location_picker.dart';
import '../common/sync_indicator.dart';
import '../inventory/inventory_providers.dart';
import '../scan/code_scanner.dart';
import 'label_dialog.dart';
import 'label_pdf.dart';
import 'label_service.dart';

class LocationsScreen extends ConsumerStatefulWidget {
  const LocationsScreen({super.key});
  @override
  ConsumerState<LocationsScreen> createState() => _LocationsScreenState();
}

class _LocationsScreenState extends ConsumerState<LocationsScreen> {
  late final Stream<List<LocationNode>> _tree = ref
      .read(locationRepoProvider)
      .watchTree();

  void _snack(String m) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _guard(Future<void> Function() f) async {
    try {
      await f();
    } catch (e) {
      if (mounted) _snack(friendlyError(e));
    }
  }

  Future<void> _create(String? parentId) async {
    final name = await _askName(context, 'New location');
    if (name == null) return;
    await _guard(
      () => ref.read(locationRepoProvider).create(name, parentId).then((_) {}),
    );
  }

  Future<void> _rename(LocationNode n) async {
    final name = await _askName(
      context,
      'Rename location',
      initial: n.location.name,
    );
    if (name == null) return;
    await _guard(
      () => ref.read(locationRepoProvider).rename(n.location.id, name),
    );
  }

  Future<void> _move(LocationNode n) async {
    final pick = await showLocationPicker(
      context,
      title: 'Move "${n.location.name}" into…',
      excludeIds: {n.location.id},
      allowTopLevel: true,
    );
    if (pick == null) return;
    await _guard(
      () =>
          ref.read(locationRepoProvider).move(n.location.id, pick.location?.id),
    );
  }

  Future<void> _delete(LocationNode n) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete "${n.location.name}"?'),
        content: const Text(
          'Only empty locations can be deleted. This syncs to all devices.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _guard(() => ref.read(locationRepoProvider).delete(n.location.id));
  }

  Future<void> _assignCode(LocationNode n) async {
    final code = await showDialog<String>(
      context: context,
      builder: (_) => _AssignCodeDialog(current: n.location.code),
    );
    if (code == null) return;
    await _guard(() async {
      await ref.read(locationRepoProvider).assignCode(n.location.id, code);
      if (mounted) {
        _snack(code.isEmpty ? 'Code removed' : 'Code assigned: $code');
      }
    });
  }

  Future<void> _label(LocationNode n) async {
    await _guard(() async {
      final code = await ensureLocationCode(
        ref.read(locationRepoProvider),
        n.location,
      );
      if (!mounted) return;
      await showLabelDialog(
        context,
        LabelData(name: n.location.name, path: n.path, code: code),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Locations'),
        actions: [
          IconButton(
            tooltip: 'Print labels',
            icon: const Icon(Icons.print_outlined),
            onPressed: () => context.push('/labels'),
          ),
          const SyncIndicator(),
          const SizedBox(width: 4),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _create(null),
        icon: const Icon(Icons.add),
        label: const Text('New location'),
      ),
      body: StreamBuilder<List<LocationNode>>(
        stream: _tree,
        builder: (context, snap) {
          final roots = snap.data;
          if (roots == null) {
            return const Center(child: CircularProgressIndicator());
          }
          if (roots.isEmpty) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Text(
                  'No locations yet. Add rooms, shelves and boxes to say '
                  'where things live.',
                  textAlign: TextAlign.center,
                ),
              ),
            );
          }
          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 900),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
                children: [
                  Card(
                    clipBehavior: Clip.antiAlias,
                    child: Column(children: [for (final r in roots) _tile(r)]),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _tile(LocationNode n) {
    final trailing = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (n.location.code != null)
          Tooltip(
            message: 'Has label code ${n.location.code}',
            child: const Icon(Icons.qr_code_2, size: 20),
          ),
        const SizedBox(width: 8),
        Badge(
          label: Text('${n.totalItemCount}'),
          isLabelVisible: n.totalItemCount > 0,
          child: const SizedBox(width: 8),
        ),
        const SizedBox(width: 8),
        _menu(n),
      ],
    );
    void showItems() {
      ref
          .read(inventoryFilterProvider.notifier)
          .update((f) => f.copyWith(locationId: n.location.id));
      context.go('/inventory');
    }

    final title = Text(n.location.name);
    final subtitle = Text(
      '${n.itemCount} here · ${n.totalItemCount} total',
      style: Theme.of(context).textTheme.bodySmall,
    );
    if (n.children.isEmpty) {
      return ListTile(
        key: ValueKey('loc-${n.location.id}'),
        leading: const Icon(Icons.inventory_2_outlined),
        title: title,
        subtitle: subtitle,
        trailing: trailing,
        onTap: showItems,
      );
    }
    return ExpansionTile(
      key: PageStorageKey('loc-${n.location.id}'),
      shape: const Border(),
      collapsedShape: const Border(),
      initiallyExpanded: n.depth == 0,
      leading: const Icon(Icons.folder_outlined),
      title: title,
      subtitle: subtitle,
      trailing: trailing,
      childrenPadding: const EdgeInsetsDirectional.only(start: 20),
      children: [for (final c in n.children) _tile(c)],
    );
  }

  Widget _menu(LocationNode n) {
    return PopupMenuButton<String>(
      tooltip: 'Location actions',
      onSelected: (v) => switch (v) {
        'items' => context.go('/inventory'),
        'add' => _create(n.location.id),
        'rename' => _rename(n),
        'move' => _move(n),
        'code' => _assignCode(n),
        'label' => _label(n),
        'delete' => _delete(n),
        _ => null,
      },
      itemBuilder: (_) => const [
        PopupMenuItem(value: 'add', child: Text('Add sub-location')),
        PopupMenuItem(value: 'rename', child: Text('Rename')),
        PopupMenuItem(value: 'move', child: Text('Move…')),
        PopupMenuDivider(),
        PopupMenuItem(value: 'code', child: Text('Assign code (scan sticker)')),
        PopupMenuItem(value: 'label', child: Text('Generate / show label')),
        PopupMenuDivider(),
        PopupMenuItem(value: 'delete', child: Text('Delete')),
      ],
    );
  }
}

Future<String?> _askName(
  BuildContext context,
  String title, {
  String initial = '',
}) {
  final c = TextEditingController(text: initial);
  final key = GlobalKey<FormState>();
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Form(
        key: key,
        child: TextFormField(
          controller: c,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Name'),
          validator: (v) => (v ?? '').trim().isEmpty ? 'Enter a name' : null,
          onFieldSubmitted: (_) {
            if (key.currentState!.validate()) Navigator.pop(ctx, c.text.trim());
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            if (key.currentState!.validate()) Navigator.pop(ctx, c.text.trim());
          },
          child: const Text('Save'),
        ),
      ],
    ),
  );
}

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
