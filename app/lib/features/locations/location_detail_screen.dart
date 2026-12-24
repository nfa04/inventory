// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/prefs.dart';
import '../../data/repos/location_repo.dart';
import '../common/empty_state.dart';
import '../common/errors.dart';
import '../common/item_row.dart';
import '../common/new_location_dialog.dart';
import '../common/sync_indicator.dart';
import '../inventory/add_item_sheet.dart';
import '../scan/scan_controller.dart' show ScanMode;
import '../scan/scan_providers.dart';
import 'location_actions.dart';
import 'location_providers.dart';
import 'locations_screen.dart' show itemCountText;

/// One location: what is inside it, and everything you can do with it.
class LocationDetailScreen extends ConsumerStatefulWidget {
  const LocationDetailScreen({super.key, required this.locationId});
  final String locationId;
  @override
  ConsumerState<LocationDetailScreen> createState() => _LocationDetailState();
}

class _LocationDetailState extends ConsumerState<LocationDetailScreen> {
  bool _withSub = true;

  Future<void> _scanHere(LocationNode n) async {
    final scan = ref.read(scanControllerProvider);
    final prefs = ref.read(uiPrefsProvider);
    scan.mode = ScanMode.add;
    await scan.setActiveLocation(n.location);
    await prefs.setLastLocationId(n.location.id);
    await prefs.pushRecentLocation(n.location.id);
    if (mounted) context.go('/scan');
  }

  Future<void> _onMenu(String v, LocationNode n) async {
    final actions = ref.read(locationActionsProvider);
    switch (v) {
      case 'sub':
        await showNewLocationDialog(context, parentId: n.location.id);
      case 'rename':
        await actions.rename(context, n);
      case 'move':
        await actions.move(context, n);
      case 'label':
        await actions.showLabel(context, n);
      case 'code':
        await actions.assignCode(context, n);
      case 'delete':
        final deleted = await actions.delete(context, n);
        if (deleted && mounted) {
          context.canPop() ? context.pop() : context.go('/locations');
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tree = ref.watch(locationTreeProvider);
    final node = (tree.value ?? const <LocationNode>[]).find(widget.locationId);
    if (node == null) {
      return Scaffold(
        appBar: AppBar(),
        body: !tree.hasValue
            ? const Center(child: CircularProgressIndicator())
            : EmptyState(
                icon: Icons.location_off_outlined,
                title: 'This location no longer exists',
                actions: [
                  FilledButton(
                    onPressed: () => context.go('/locations'),
                    child: const Text('All locations'),
                  ),
                ],
              ),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(node.location.name),
        actions: [
          const SyncIndicator(),
          PopupMenuButton<String>(
            key: const Key('locationMenu'),
            tooltip: 'Location actions',
            onSelected: (v) => _onMenu(v, node),
            itemBuilder: (_) => [
              _item(
                'sub',
                Icons.create_new_folder_outlined,
                'Add sub-location',
              ),
              _item('rename', Icons.edit_outlined, 'Rename'),
              _item('move', Icons.drive_file_move_outlined, 'Move'),
              const PopupMenuDivider(),
              _item('label', Icons.qr_code_2, 'Show or print label'),
              _item('code', Icons.qr_code_scanner, 'Use an existing sticker'),
              const PopupMenuDivider(),
              _item('delete', Icons.delete_outline, 'Delete'),
            ],
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: _content(node, tree.value!),
        ),
      ),
    );
  }

  PopupMenuItem<String> _item(String value, IconData icon, String text) =>
      PopupMenuItem(
        value: value,
        child: Row(
          children: [
            Icon(icon, size: 20),
            const SizedBox(width: 12),
            Flexible(child: Text(text)),
          ],
        ),
      );

  /// The locations above [node], outermost first.
  List<LocationNode> _ancestors(LocationNode node, List<LocationNode> roots) {
    final out = <LocationNode>[];
    var cur = roots.find(node.location.parentId);
    while (cur != null && out.length < 64) {
      out.insert(0, cur);
      cur = roots.find(cur.location.parentId);
    }
    return out;
  }

  Widget _content(LocationNode node, List<LocationNode> roots) {
    final tt = Theme.of(context).textTheme;
    final hasSub = node.children.isNotEmpty;
    final withSub = hasSub && _withSub;
    final items = ref.watch(
      locationItemsProvider((id: node.location.id, withSub: withSub)),
    );
    final above = _ancestors(node, roots);

    final header = <Widget>[
      if (above.isNotEmpty)
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final a in above) ...[
              TextButton(
                onPressed: () => context.push('/locations/${a.location.id}'),
                child: Text(a.location.name),
              ),
              const Icon(Icons.chevron_right, size: 16),
            ],
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(node.location.name),
            ),
          ],
        ),
      const SizedBox(height: 8),
      Row(
        children: [
          Expanded(
            child: FilledButton.icon(
              key: const Key('scanHere'),
              onPressed: () => _scanHere(node),
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('Scan into here'),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: FilledButton.tonalIcon(
              key: const Key('addHere'),
              onPressed: () =>
                  showAddItemSheet(context, location: node.location),
              icon: const Icon(Icons.add),
              label: const Text('Add item'),
            ),
          ),
        ],
      ),
      if (hasSub) ...[
        const SizedBox(height: 24),
        Text('Inside', style: tt.titleMedium),
        const SizedBox(height: 8),
        Card(
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              for (final c in node.children)
                ListTile(
                  key: ValueKey('sub-${c.location.id}'),
                  leading: const Icon(Icons.inventory_2_outlined),
                  title: Text(c.location.name),
                  subtitle: Text(itemCountText(c.totalItemCount)),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push('/locations/${c.location.id}'),
                ),
            ],
          ),
        ),
      ],
      const SizedBox(height: 24),
      Row(
        children: [
          Expanded(child: Text('Items', style: tt.titleMedium)),
          if (hasSub)
            FilterChip(
              key: const Key('withSub'),
              label: const Text('Include sub-locations'),
              selected: _withSub,
              onSelected: (v) => setState(() => _withSub = v),
            ),
        ],
      ),
      const SizedBox(height: 8),
    ];

    final list = items.value;
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
      itemCount:
          header.length + (list == null || list.isEmpty ? 1 : list.length),
      itemBuilder: (context, i) {
        if (i < header.length) return header[i];
        if (list == null) {
          return items.hasError
              ? Text(friendlyError(items.error!))
              : const LinearProgressIndicator();
        }
        if (list.isEmpty) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Text('Nothing here yet.', textAlign: TextAlign.center),
          );
        }
        final v = list[i - header.length];
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: ItemRow(
            key: ValueKey('item-${v.item.id}'),
            view: v,
            showLocation: v.item.locationId != node.location.id,
          ),
        );
      },
    );
  }
}
