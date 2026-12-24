// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/models.dart';
import '../../core/prefs.dart';
import '../../core/providers.dart';
import '../../data/sync/sync_engine.dart';
import '../common/sync_indicator.dart';

/// The app's own version (pubspec `version:`), read from the platform.
final appVersionProvider = FutureProvider<String>((ref) async {
  try {
    return (await PackageInfo.fromPlatform()).version;
  } catch (_) {
    return '?';
  }
});

final aboutProvider = FutureProvider.autoDispose<AboutInfo>(
  (ref) => ref.watch(apiClientProvider).about(),
);

final syncIssueCountProvider = StreamProvider.autoDispose<int>(
  (ref) => ref.watch(syncIssuesRepoProvider).watchIssues().map((l) => l.length),
);

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  Future<void> _logout(BuildContext context, WidgetRef ref) async {
    final pending =
        (ref.read(syncStatusProvider).value ?? const SyncStatus()).pendingCount;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: Icon(pending > 0 ? Icons.warning_amber_rounded : Icons.logout),
        title: const Text('Sign out?'),
        content: Text(
          pending > 0
              ? '$pending change${pending == 1 ? '' : 's'} have not been '
                    'uploaded yet. Signing out removes the local data, so '
                    'they would be LOST. Connect to the server and sync first.'
              : 'Local data on this device will be removed. It stays on the '
                    'server.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: pending > 0
                ? FilledButton.styleFrom(
                    backgroundColor: Theme.of(ctx).colorScheme.error,
                    foregroundColor: Theme.of(ctx).colorScheme.onError,
                  )
                : null,
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(pending > 0 ? 'Sign out anyway' : 'Sign out'),
          ),
        ],
      ),
    );
    if (ok == true) await ref.read(authControllerProvider.notifier).logout();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authControllerProvider);
    final user = auth.user;
    final status = ref.watch(syncStatusProvider).value ?? const SyncStatus();
    final themeMode = ref.watch(themeModeProvider);
    final expiry = ref.watch(expiryPromptProvider);
    final issues = ref.watch(syncIssueCountProvider).value ?? 0;
    final about = ref.watch(aboutProvider);
    final tt = Theme.of(context).textTheme;

    Widget section(String title, List<Widget> children) => Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: Text(
              title,
              style: tt.titleSmall?.copyWith(
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
          ),
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ],
      ),
    );

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              section('Account', [
                ListTile(
                  leading: const CircleAvatar(child: Icon(Icons.person)),
                  title: Text(user?.username ?? 'Not signed in'),
                  subtitle: Text(user == null ? '' : 'Role: ${user.role}'),
                ),
                ListTile(
                  leading: const Icon(Icons.dns_outlined),
                  title: const Text('Server'),
                  subtitle: SelectableText(auth.serverUrl ?? '—'),
                ),
                ListTile(
                  key: const Key('logoutTile'),
                  leading: const Icon(Icons.logout),
                  title: const Text('Sign out'),
                  onTap: () => _logout(context, ref),
                ),
              ]),
              section('Sync', [
                ListTile(
                  leading: const Icon(Icons.sync),
                  title: Text(syncSummary(status)),
                  subtitle: const Text('Tap to sync now'),
                  onTap: () => ref.read(syncEngineProvider).syncNow(),
                ),
                ListTile(
                  leading: Badge(
                    isLabelVisible: issues > 0,
                    label: Text('$issues'),
                    child: const Icon(Icons.report_problem_outlined),
                  ),
                  title: const Text('Sync issues'),
                  subtitle: Text(
                    issues == 0
                        ? 'No rejected changes'
                        : '$issues change${issues == 1 ? '' : 's'} rejected by the server',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push('/sync-issues'),
                ),
              ]),
              section('Appearance', [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text('Theme'),
                      const SizedBox(height: 8),
                      SegmentedButton<ThemeMode>(
                        key: const Key('themeMode'),
                        segments: const [
                          ButtonSegment(
                            value: ThemeMode.system,
                            icon: Icon(Icons.brightness_auto),
                            label: Text('System'),
                          ),
                          ButtonSegment(
                            value: ThemeMode.light,
                            icon: Icon(Icons.light_mode),
                            label: Text('Light'),
                          ),
                          ButtonSegment(
                            value: ThemeMode.dark,
                            icon: Icon(Icons.dark_mode),
                            label: Text('Dark'),
                          ),
                        ],
                        selected: {themeMode},
                        onSelectionChanged: (s) =>
                            ref.read(themeModeProvider.notifier).set(s.first),
                      ),
                    ],
                  ),
                ),
              ]),
              section('Scanning', [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text('Ask for an expiry date after adding'),
                      const SizedBox(height: 8),
                      SegmentedButton<ExpiryPromptMode>(
                        key: const Key('expiryMode'),
                        showSelectedIcon: false,
                        segments: [
                          for (final m in ExpiryPromptMode.values)
                            ButtonSegment(value: m, label: Text(m.label)),
                        ],
                        selected: {expiry},
                        onSelectionChanged: (s) => ref
                            .read(expiryPromptProvider.notifier)
                            .set(s.first),
                      ),
                    ],
                  ),
                ),
              ]),
              section('Household', [
                if (user?.isAdmin ?? false)
                  ListTile(
                    leading: const Icon(Icons.group_outlined),
                    title: const Text('Users'),
                    subtitle: const Text('Create, disable, reset passwords'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => context.push('/users'),
                  ),
                ListTile(
                  leading: const Icon(Icons.print_outlined),
                  title: const Text('Print location labels'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push('/labels'),
                ),
              ]),
              section('About', [
                ListTile(
                  leading: const Icon(Icons.info_outline),
                  title: const Text('Home Inventory'),
                  subtitle: Text(
                    'App version ${ref.watch(appVersionProvider).value ?? ''}'
                    '${about.value == null ? '' : ' · server ${about.value!.version}'}',
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.gavel),
                  title: const Text('License: AGPL-3.0-or-later'),
                  subtitle: const Text(
                    'Free software. You may use, study, share and change it.',
                  ),
                  onTap: () => launchUrl(
                    Uri.parse('https://www.gnu.org/licenses/agpl-3.0.html'),
                    mode: LaunchMode.externalApplication,
                  ),
                ),
                about.when(
                  data: (a) => ListTile(
                    leading: const Icon(Icons.code),
                    title: const Text('Source code'),
                    subtitle: Text(a.sourceUrl ?? 'Not provided by the server'),
                    onTap: a.sourceUrl == null
                        ? null
                        : () => launchUrl(
                            Uri.parse(a.sourceUrl!),
                            mode: LaunchMode.externalApplication,
                          ),
                  ),
                  loading: () => const ListTile(
                    leading: Icon(Icons.code),
                    title: Text('Source code'),
                    subtitle: Text('Loading…'),
                  ),
                  error: (_, _) => const ListTile(
                    leading: Icon(Icons.code),
                    title: Text('Source code'),
                    subtitle: Text('Unavailable (server unreachable)'),
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.description_outlined),
                  title: const Text('Open-source licenses'),
                  onTap: () => showLicensePage(
                    context: context,
                    applicationName: 'Home Inventory',
                    applicationVersion: ref.read(appVersionProvider).value,
                    applicationLegalese:
                        'AGPL-3.0-or-later. Product data © Open Food Facts '
                        'contributors, ODbL.',
                  ),
                ),
              ]),
            ],
          ),
        ),
      ),
    );
  }
}
