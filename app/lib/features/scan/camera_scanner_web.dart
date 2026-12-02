// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:js_interop';
import 'dart:ui_web' as ui_web;

import 'package:flutter/material.dart';
import 'package:web/web.dart' as web;

/// Web camera scanning: vendored @zxing/library (web/zxing-library.min.js)
/// decoding a <video> element shown through HtmlElementView.
bool get cameraScanningSupported => true;

@JS('ZXing.BrowserMultiFormatReader')
extension type _Reader._(JSObject _) implements JSObject {
  external factory _Reader();
  external JSPromise<JSAny?> decodeFromVideoDevice(
    JSString? deviceId,
    web.HTMLVideoElement video,
    JSFunction callback,
  );
  external void reset();
}

extension type _Result._(JSObject _) implements JSObject {
  external JSString getText();
}

int _viewCounter = 0;

Widget buildCameraScanner(
  ValueChanged<String> onCode,
  ValueChanged<String> onFailed,
) => _WebScanner(onCode: onCode, onFailed: onFailed);

class _WebScanner extends StatefulWidget {
  const _WebScanner({required this.onCode, required this.onFailed});
  final ValueChanged<String> onCode;
  final ValueChanged<String> onFailed;
  @override
  State<_WebScanner> createState() => _WebScannerState();
}

class _WebScannerState extends State<_WebScanner> {
  late final String _viewType = 'zxing-video-${_viewCounter++}';
  _Reader? _reader;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    final video = web.HTMLVideoElement()
      ..autoplay = true
      ..muted = true
      ..setAttribute('playsinline', 'true');
    video.style
      ..width = '100%'
      ..height = '100%'
      ..objectFit = 'cover';
    ui_web.platformViewRegistry.registerViewFactory(
      _viewType,
      (int _) => video,
    );
    _start(video);
  }

  Future<void> _start(web.HTMLVideoElement video) async {
    try {
      final reader = _Reader();
      _reader = reader;
      void cb(JSAny? result, JSAny? error) {
        if (_disposed || result == null) return;
        final text = _Result._(result as JSObject).getText().toDart;
        if (text.isNotEmpty) widget.onCode(text);
      }

      await reader.decodeFromVideoDevice(null, video, cb.toJS).toDart;
    } catch (e) {
      if (!_disposed) {
        widget.onFailed(
          'Camera unavailable or permission denied (HTTPS is required). '
          'Type the code instead.',
        );
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    try {
      _reader?.reset();
    } catch (_) {}
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => HtmlElementView(viewType: _viewType);
}
