// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../app/adaptive_scaffold.dart';
import 'sync_indicator.dart';

/// Sync state plus, on phones, the way into Settings. Wider windows have
/// Settings at the bottom of the navigation rail instead.
List<Widget> appBarActions(BuildContext context) => [
  const SyncIndicator(),
  if (windowSizeFor(MediaQuery.sizeOf(context).width) == WindowSize.compact)
    IconButton(
      key: const Key('settingsButton'),
      tooltip: 'Settings',
      icon: const Icon(Icons.settings_outlined),
      onPressed: () => context.push('/settings'),
    ),
  const SizedBox(width: 4),
];
