// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/providers.dart';
import '../../data/repos/sync_issues_repo.dart';

final _issuesProvider = StreamProvider.autoDispose<List<SyncIssue>>(
  (ref) => ref.watch(syncIssuesRepoProvider).watchIssues(),
);

class SyncIssuesScreen extends ConsumerWidget {
  const SyncIssuesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final issues = ref.watch(_issuesProvider).value ?? const <SyncIssue>[];
    final repo = ref.read(syncIssuesRepoProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Sync issues'),
        actions: [
          if (issues.isNotEmpty)
            TextButton(
              onPressed: repo.discardAll,
              child: const Text('Discard all'),
            ),
        ],
      ),
      body: issues.isEmpty
          ? const Center(child: Text('No rejected changes. All good.'))
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const Padding(
                  padding: EdgeInsets.only(bottom: 12),
                  child: Text(
                    'The server refused these local changes. Discarding '
                    'removes them from this device.',
                  ),
                ),
                for (final i in issues)
                  Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      leading: const Icon(Icons.error_outline),
                      title: Text('${i.entity} · ${i.kind}'),
                      subtitle: Text(
                        '${i.error}\n'
                        '${DateFormat.yMMMd().add_Hm().format(i.createdAt.toLocal())}',
                      ),
                      isThreeLine: true,
                      trailing: IconButton(
                        tooltip: 'Discard',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () => repo.discard(i.id),
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}
