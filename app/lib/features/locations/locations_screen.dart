// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../data/repos/location_repo.dart';
import '../common/app_bar_actions.dart';
import '../common/empty_state.dart';
import '../common/errors.dart';
import '../common/new_location_dialog.dart';
import 'location_providers.dart';

/// "1 item" / "3 items" / "Empty".
String itemCountText(int n) => switch (n) {
  0 => 'Empty',
  1 => '1 item',
  _ => '$n items',
};

/// The location tree. Tapping a row always opens that location; the chevron
/// only shows or hides what is inside.
class LocationsScreen extends ConsumerStatefulWidget {
  const LocationsScreen({super.key});
  @override
  ConsumerState<LocationsScreen> createState() => _LocationsScreenState();
}

class _LocationsScreenState extends ConsumerState<LocationsScreen> {
  /// Explicitly opened/closed locations; the top level starts open.
  final _open = <String, bool>{};
  String _query = '';

  bool _isOpen(LocationNode n) => _open[n.location.id] ?? n.depth == 0;

  List<LocationNode> _rows(List<LocationNode> roots) {
    final q = _query.trim().toLowerCase();
    if (q.isNotEmpty) {
      return roots.allNodes
          .where((n) => n.path.toLowerCase().contains(q))
          .toList();
    }
    final out = <LocationNode>[];
    void walk(LocationNode n) {
      out.add(n);
      if (_isOpen(n)) n.children.forEach(walk);
    }

    roots.forEach(walk);
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final tree = ref.watch(locationTreeProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Locations'),
        actions: [
          IconButton(
            tooltip: 'Print labels',
            icon: const Icon(Icons.print_outlined),
            onPressed: () => context.push('/labels'),
          ),
          ...appBarActions(context),
        ],
      ),
      floatingActionButton: tree.value?.isEmpty ?? true
          ? null
          : FloatingActionButton.extended(
              key: const Key('newLocation'),
              onPressed: () => showNewLocationDialog(context),
              icon: const Icon(Icons.add),
              label: const Text('New location'),
            ),
      body: tree.when(
        skipLoadingOnReload: true,
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text(friendlyError(e))),
        data: (roots) => roots.isEmpty
            ? EmptyState(
                icon: Icons.add_location_alt_outlined,
                title: 'No locations yet',
                message:
                    'Add rooms, shelves and boxes to say where things live. '
                    'Each one can get a printed label to scan.',
                actions: [
                  FilledButton.icon(
                    onPressed: () => showNewLocationDialog(context),
                    icon: const Icon(Icons.add),
                    label: const Text('Create your first location'),
                  ),
                ],
              )
            : _list(roots),
      ),
    );
  }

  Widget _list(List<LocationNode> roots) {
    final rows = _rows(roots);
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: SearchBar(
                key: const Key('locationsSearch'),
                hintText: 'Search locations',
                elevation: const WidgetStatePropertyAll(0),
                leading: const Padding(
                  padding: EdgeInsets.only(left: 8),
                  child: Icon(Icons.search),
                ),
                onChanged: (v) => setState(() => _query = v),
              ),
            ),
            Expanded(
              child: rows.isEmpty
                  ? const EmptyState(
                      icon: Icons.search_off,
                      title: 'No locations found',
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(8, 0, 8, 96),
                      itemCount: rows.length,
                      itemBuilder: (_, i) => _row(rows[i]),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(LocationNode n) {
    final searching = _query.trim().isNotEmpty;
    final open = _isOpen(n);
    return Padding(
      key: ValueKey('loc-${n.location.id}'),
      padding: EdgeInsetsDirectional.only(start: searching ? 0 : n.depth * 24),
      child: ListTile(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        contentPadding: const EdgeInsetsDirectional.only(start: 4, end: 12),
        horizontalTitleGap: 4,
        leading: searching || n.children.isEmpty
            ? const SizedBox(
                width: 48,
                child: Icon(Icons.inventory_2_outlined, size: 20),
              )
            : IconButton(
                key: ValueKey('toggle-${n.location.id}'),
                tooltip: open ? 'Collapse' : 'Expand',
                icon: Icon(open ? Icons.expand_more : Icons.chevron_right),
                onPressed: () => setState(() => _open[n.location.id] = !open),
              ),
        title: Text(searching ? n.path : n.location.name),
        trailing: Text(itemCountText(n.totalItemCount)),
        onTap: () => context.push('/locations/${n.location.id}'),
      ),
    );
  }
}
