// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/providers.dart';
import '../../data/sync/sync_engine.dart';

String syncSummary(SyncStatus s) {
  final pending = s.pendingCount > 0 ? ' · ${s.pendingCount} pending' : '';
  switch (s.state) {
    case SyncPhase.syncing:
      return 'Syncing…$pending';
    case SyncPhase.offline:
      return 'Offline$pending';
    case SyncPhase.error:
      return 'Sync problem$pending';
    case SyncPhase.idle:
      final t = s.lastSyncedAt;
      if (t == null) return 'Not synced yet$pending';
      return 'Synced ${DateFormat.Hm().format(t.toLocal())}$pending';
  }
}

/// App-bar button showing the sync state; tap for details / "Sync now".
class SyncIndicator extends ConsumerWidget {
  const SyncIndicator({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(syncStatusProvider).value ?? const SyncStatus();
    final cs = Theme.of(context).colorScheme;
    final (icon, color) = switch (s.state) {
      SyncPhase.idle => (Icons.cloud_done_outlined, cs.onSurfaceVariant),
      SyncPhase.syncing => (Icons.sync, cs.primary),
      SyncPhase.offline => (Icons.cloud_off_outlined, cs.tertiary),
      SyncPhase.error => (Icons.error_outline, cs.error),
    };
    return IconButton(
      key: const Key('syncIndicator'),
      tooltip: syncSummary(s),
      icon: Badge(
        isLabelVisible: s.pendingCount > 0,
        label: Text('${s.pendingCount}'),
        child: Icon(icon, color: color),
      ),
      onPressed: () => showDialog<void>(
        context: context,
        builder: (_) => const _SyncDialog(),
      ),
    );
  }
}

class _SyncDialog extends ConsumerWidget {
  const _SyncDialog();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(syncStatusProvider).value ?? const SyncStatus();
    return AlertDialog(
      icon: const Icon(Icons.sync),
      title: Text(syncSummary(s)),
      content: Text(
        [
          if (s.lastSyncedAt != null)
            'Last sync: ${DateFormat.yMMMd().add_Hm().format(s.lastSyncedAt!.toLocal())}',
          'Changes waiting to upload: ${s.pendingCount}',
          if (s.state == SyncPhase.offline)
            'The server is unreachable. Everything keeps working offline and '
                'syncs when the connection returns.',
          if (s.error != null) s.error!,
        ].join('\n'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        FilledButton.icon(
          onPressed: s.state == SyncPhase.syncing
              ? null
              : () => ref.read(syncEngineProvider).syncNow(),
          icon: const Icon(Icons.sync),
          label: const Text('Sync now'),
        ),
      ],
    );
  }
}
