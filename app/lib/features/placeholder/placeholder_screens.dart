// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import '../../core/providers.dart';

/// PLACEHOLDER screens: the UI work replaces these (keep the routes in
/// lib/router.dart, swap the builders).

class LoginPlaceholder extends ConsumerStatefulWidget {
  const LoginPlaceholder({super.key});
  @override
  ConsumerState<LoginPlaceholder> createState() => _LoginPlaceholderState();
}

class _LoginPlaceholderState extends ConsumerState<LoginPlaceholder> {
  late final _url = TextEditingController(
    text: ref.read(authControllerProvider).serverUrl,
  );
  final _user = TextEditingController();
  final _pass = TextEditingController();
  String? _error;
  bool _busy = false;

  Future<void> _login() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(authControllerProvider.notifier)
          .login(_url.text, _user.text.trim(), _pass.text);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Home Inventory')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: ListView(
            padding: const EdgeInsets.all(24),
            shrinkWrap: true,
            children: [
              TextField(
                controller: _url,
                decoration: const InputDecoration(labelText: 'Server URL'),
                keyboardType: TextInputType.url,
              ),
              TextField(
                controller: _user,
                decoration: const InputDecoration(labelText: 'Username'),
              ),
              TextField(
                controller: _pass,
                decoration: const InputDecoration(labelText: 'Password'),
                obscureText: true,
                onSubmitted: (_) => _login(),
              ),
              const SizedBox(height: 16),
              if (_error != null)
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              FilledButton(
                onPressed: _busy ? null : _login,
                child: const Text('Sign in'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class HomePlaceholder extends ConsumerWidget {
  const HomePlaceholder({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(syncStatusProvider).value;
    final user = ref.watch(authControllerProvider).user;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Home Inventory'),
        actions: [
          IconButton(
            tooltip: 'Sync now',
            icon: const Icon(Icons.sync),
            onPressed: () => ref.read(syncEngineProvider).syncNow(),
          ),
          IconButton(
            tooltip: 'Sign out',
            icon: const Icon(Icons.logout),
            onPressed: () => ref.read(authControllerProvider.notifier).logout(),
          ),
        ],
      ),
      body: Center(
        child: Text(
          'Signed in as ${user?.username}\n'
          'Sync: ${status?.state.name ?? '?'}, pending ${status?.pendingCount ?? 0}',
          textAlign: TextAlign.center,
        ),
      ),
    );
  }
}
