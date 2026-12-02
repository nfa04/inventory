// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../common/errors.dart';

final usersProvider = FutureProvider.autoDispose<List<ApiUser>>(
  (ref) => ref.watch(apiClientProvider).listUsers(),
);

class UsersScreen extends ConsumerWidget {
  const UsersScreen({super.key});

  Future<void> _run(
    BuildContext context,
    WidgetRef ref,
    Future<Object?> Function() f,
  ) async {
    try {
      await f();
      ref.invalidate(usersProvider);
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(friendlyError(e))));
      }
    }
  }

  Future<void> _create(BuildContext context, WidgetRef ref) async {
    final r = await showDialog<({String user, String pass, String role})>(
      context: context,
      builder: (_) => const _NewUserDialog(),
    );
    if (r == null || !context.mounted) return;
    await _run(
      context,
      ref,
      () => ref
          .read(apiClientProvider)
          .createUser(username: r.user, password: r.pass, role: r.role),
    );
  }

  Future<void> _resetPassword(
    BuildContext context,
    WidgetRef ref,
    ApiUser u,
  ) async {
    final c = TextEditingController();
    final pass = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('New password for ${u.username}'),
        content: TextField(
          controller: c,
          autofocus: true,
          obscureText: true,
          decoration: const InputDecoration(labelText: 'New password'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (c.text.isNotEmpty) Navigator.pop(ctx, c.text);
            },
            child: const Text('Reset'),
          ),
        ],
      ),
    );
    if (pass == null || !context.mounted) return;
    await _run(
      context,
      ref,
      () => ref.read(apiClientProvider).updateUser(u.id, password: pass),
    );
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Password changed for ${u.username}')),
      );
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(usersProvider);
    final me = ref.watch(authControllerProvider).user;
    return Scaffold(
      appBar: AppBar(title: const Text('Users')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _create(context, ref),
        icon: const Icon(Icons.person_add_alt_1),
        label: const Text('New user'),
      ),
      body: async.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(friendlyError(e)),
              TextButton(
                onPressed: () => ref.invalidate(usersProvider),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
        data: (users) => Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
              children: [
                for (final u in users)
                  Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      leading: CircleAvatar(
                        child: Text(u.username.characters.first.toUpperCase()),
                      ),
                      title: Text(
                        u.username + (u.id == me?.id ? ' (you)' : ''),
                        style: u.disabled
                            ? const TextStyle(
                                decoration: TextDecoration.lineThrough,
                              )
                            : null,
                      ),
                      subtitle: Wrap(
                        spacing: 8,
                        children: [
                          Chip(
                            label: Text(u.role),
                            visualDensity: VisualDensity.compact,
                          ),
                          if (u.disabled)
                            const Chip(
                              label: Text('disabled'),
                              visualDensity: VisualDensity.compact,
                            ),
                        ],
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Reset password',
                            icon: const Icon(Icons.password),
                            onPressed: () => _resetPassword(context, ref, u),
                          ),
                          Switch(
                            value: !u.disabled,
                            onChanged: u.id == me?.id
                                ? null
                                : (enabled) => _run(
                                    context,
                                    ref,
                                    () => ref
                                        .read(apiClientProvider)
                                        .updateUser(u.id, disabled: !enabled),
                                  ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _NewUserDialog extends StatefulWidget {
  const _NewUserDialog();
  @override
  State<_NewUserDialog> createState() => _NewUserDialogState();
}

class _NewUserDialogState extends State<_NewUserDialog> {
  final _form = GlobalKey<FormState>();
  final _user = TextEditingController();
  final _pass = TextEditingController();
  String _role = 'member';

  @override
  void dispose() {
    _user.dispose();
    _pass.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('New user'),
      content: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              controller: _user,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Username'),
              validator: (v) =>
                  (v ?? '').trim().isEmpty ? 'Enter a username' : null,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _pass,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Password'),
              validator: (v) =>
                  (v ?? '').length < 8 ? 'At least 8 characters' : null,
            ),
            const SizedBox(height: 12),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'member', label: Text('Member')),
                ButtonSegment(value: 'admin', label: Text('Admin')),
              ],
              selected: {_role},
              onSelectionChanged: (s) => setState(() => _role = s.first),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            if (_form.currentState!.validate()) {
              Navigator.pop(context, (
                user: _user.text.trim(),
                pass: _pass.text,
                role: _role,
              ));
            }
          },
          child: const Text('Create'),
        ),
      ],
    );
  }
}
