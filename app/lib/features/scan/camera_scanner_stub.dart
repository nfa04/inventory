// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/widgets.dart';

/// Fallback for platforms without a camera implementation.
bool get cameraScanningSupported => false;

Widget buildCameraScanner(
  ValueChanged<String> onCode,
  ValueChanged<String> onFailed,
) => const SizedBox.shrink();
