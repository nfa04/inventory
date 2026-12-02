// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/prefs.dart';
import '../../core/providers.dart';
import '../../data/db/database.dart';
import '../../data/repos/location_repo.dart';

/// Result of [showLocationPicker]. [location] == null means "top level".
class LocationPick {
  const LocationPick(this.location);
  final Location? location;
}

/// Bottom sheet with the location tree, search and recently used locations.
/// Returns null when dismissed. Locations in [excludeIds] and everything below
/// them are hidden (e.g. when moving a location).
Future<LocationPick?> showLocationPicker(
  BuildContext context, {
  String title = 'Choose location',
  Set<String> excludeIds = const {},
  bool allowTopLevel = false,
}) {
  return showModalBottomSheet<LocationPick>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    constraints: const BoxConstraints(maxWidth: 640),
    builder: (_) => LocationPickerSheet(
      title: title,
      excludeIds: excludeIds,
      allowTopLevel: allowTopLevel,
    ),
  );
}

class LocationPickerSheet extends ConsumerStatefulWidget {
  const LocationPickerSheet({
    super.key,
    required this.title,
    this.excludeIds = const {},
    this.allowTopLevel = false,
  });
  final String title;
  final Set<String> excludeIds;
  final bool allowTopLevel;

  @override
  ConsumerState<LocationPickerSheet> createState() => _PickerState();
}

class _PickerState extends ConsumerState<LocationPickerSheet> {
  late final Stream<List<LocationNode>> _tree = ref
      .read(locationRepoProvider)
      .watchTree();
  String _query = '';

  List<LocationNode> _visible(List<LocationNode> roots) {
    final out = <LocationNode>[];
    void walk(LocationNode n) {
      if (widget.excludeIds.contains(n.location.id)) return;
      out.add(n);
      n.children.forEach(walk);
    }

    roots.forEach(walk);
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height * 0.8;
    final recentIds = ref.read(uiPrefsProvider).recentLocationIds;
    return SizedBox(
      height: height,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: StreamBuilder<List<LocationNode>>(
          stream: _tree,
          builder: (context, snap) {
            final nodes = _visible(snap.data ?? const []);
            final q = _query.trim().toLowerCase();
            final shown = q.isEmpty
                ? nodes
                : nodes.where((n) => n.path.toLowerCase().contains(q)).toList();
            final byId = {for (final n in nodes) n.location.id: n};
            final recents = [
              for (final id in recentIds)
                if (byId[id] != null) byId[id]!,
            ];
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.title,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 12),
                      SearchBar(
                        key: const Key('locationSearch'),
                        hintText: 'Search locations',
                        leading: const Icon(Icons.search),
                        elevation: const WidgetStatePropertyAll(0),
                        onChanged: (v) => setState(() => _query = v),
                      ),
                      if (q.isEmpty && recents.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Text(
                          'Recent',
                          style: Theme.of(context).textTheme.labelLarge,
                        ),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 8,
                          children: [
                            for (final n in recents)
                              ActionChip(
                                avatar: const Icon(Icons.history, size: 18),
                                label: Text(n.location.name),
                                tooltip: n.path,
                                onPressed: () => Navigator.pop(
                                  context,
                                  LocationPick(n.location),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                if (widget.allowTopLevel && q.isEmpty)
                  ListTile(
                    leading: const Icon(Icons.home_work_outlined),
                    title: const Text('Top level (no parent)'),
                    onTap: () =>
                        Navigator.pop(context, const LocationPick(null)),
                  ),
                Expanded(
                  child: shown.isEmpty
                      ? Center(
                          child: Text(
                            snap.hasData ? 'No locations found' : 'Loading…',
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                        )
                      : ListView.builder(
                          itemCount: shown.length,
                          itemBuilder: (context, i) {
                            final n = shown[i];
                            final searching = q.isNotEmpty;
                            return ListTile(
                              key: ValueKey('loc-${n.location.id}'),
                              contentPadding: EdgeInsetsDirectional.only(
                                start: 16.0 + (searching ? 0 : n.depth * 20.0),
                                end: 16,
                              ),
                              leading: Icon(
                                n.children.isEmpty
                                    ? Icons.inventory_2_outlined
                                    : Icons.folder_outlined,
                              ),
                              title: Text(searching ? n.path : n.location.name),
                              trailing: n.itemCount > 0
                                  ? Text('${n.itemCount}')
                                  : null,
                              onTap: () => Navigator.pop(
                                context,
                                LocationPick(n.location),
                              ),
                            );
                          },
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
