// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_zxing/flutter_zxing.dart';

/// flutter_zxing (zxing-cpp) only has a camera on Android and iOS.
bool get cameraScanningSupported => Platform.isAndroid || Platform.isIOS;

Widget buildCameraScanner(
  ValueChanged<String> onCode,
  ValueChanged<String> onFailed,
) {
  return ReaderWidget(
    codeFormat: Format.any,
    tryHarder: false,
    showGallery: false,
    showToggleCamera: false,
    showScannerOverlay: true,
    cropPercent: 0.7,
    scanDelay: const Duration(milliseconds: 300),
    scanDelaySuccess: const Duration(milliseconds: 300),
    resolution: ResolutionPreset.high,
    onControllerCreated: (controller, error) {
      if (error != null || controller == null) {
        onFailed(
          'Camera unavailable or permission denied. '
          'Type the code instead.',
        );
      }
    },
    onScan: (result) {
      final text = result.text;
      if (result.isValid && text != null && text.isNotEmpty) onCode(text);
    },
  );
}
