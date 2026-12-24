// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../data/repos/location_repo.dart';
import '../common/app_bar_actions.dart';
import '../common/empty_state.dart';
import '../common/errors.dart';
import '../common/hiding_fab.dart';
import '../common/new_location_dialog.dart';
import 'location_providers.dart';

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
    return HidingFab(
      builder: (context, showFab) => Scaffold(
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
        floatingActionButton: !showFab || (tree.value?.isEmpty ?? true)
            ? null
            : FloatingActionButton.extended(
                heroTag: null, // several tabs are alive at once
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
      ),
    );
  }

  Widget _list(List<LocationNode> roots) {
    final searching = _query.trim().isNotEmpty;
    // One card per top-level location; search results share one.
    final cards = searching
        ? [_rows(roots)]
        : [
            for (final r in roots) _rows([r]),
          ];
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
                leading: const Padding(
                  padding: EdgeInsets.only(left: 8),
                  child: Icon(Icons.search),
                ),
                onChanged: (v) => setState(() => _query = v),
              ),
            ),
            Expanded(
              child: cards.first.isEmpty
                  ? const EmptyState(
                      icon: Icons.search_off,
                      title: 'No locations found',
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
                      itemCount: cards.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (_, i) => Card(
                        clipBehavior: Clip.antiAlias,
                        child: Column(
                          children: [
                            for (final n in cards[i])
                              _row(n, searching: searching),
                          ],
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(LocationNode n, {required bool searching}) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final open = _isOpen(n);
    final top = n.depth == 0 && !searching;
    return ListTile(
      key: ValueKey('loc-${n.location.id}'),
      contentPadding: EdgeInsetsDirectional.only(
        start: 12 + (searching ? 0 : n.depth * 24),
        end: 4,
      ),
      horizontalTitleGap: 12,
      leading: CircleAvatar(
        radius: 20,
        backgroundColor: top ? cs.primaryContainer : cs.surfaceContainerHigh,
        foregroundColor: top ? cs.onPrimaryContainer : cs.onSurfaceVariant,
        child: Icon(locationIcon(n), size: 20),
      ),
      title: Text(
        searching ? n.path : n.location.name,
        style: top ? tt.titleMedium : null,
      ),
      subtitle: Text(itemCountText(n.totalItemCount)),
      trailing: searching || n.children.isEmpty
          ? null
          : IconButton(
              key: ValueKey('toggle-${n.location.id}'),
              tooltip: open
                  ? 'Hide what is inside ${n.location.name}'
                  : 'Show what is inside ${n.location.name}',
              icon: Icon(open ? Icons.expand_less : Icons.expand_more),
              onPressed: () => setState(() => _open[n.location.id] = !open),
            ),
      onTap: () => context.push('/locations/${n.location.id}'),
    );
  }
}
