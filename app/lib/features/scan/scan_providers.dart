// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/prefs.dart';
import '../../core/providers.dart';
import 'scan_controller.dart';

/// One scan session for the app's lifetime (survives tab switches).
final scanControllerProvider = Provider<ScanController>((ref) {
  final c = ScanController(
    locations: ref.watch(locationRepoProvider),
    products: ref.watch(productRepoProvider),
    items: ref.watch(itemRepoProvider),
    expiryMode: ref.read(expiryPromptProvider),
  );
  ref.listen(expiryPromptProvider, (_, m) => c.expiryMode = m);
  ref.onDispose(c.dispose);
  return c;
});
