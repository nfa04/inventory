// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';

import 'camera_scanner_stub.dart'
    if (dart.library.js_interop) 'camera_scanner_web.dart'
    if (dart.library.io) 'camera_scanner_io.dart'
    as camera;

/// One scanner interface for every platform.
///
///  - Android / iOS: camera via flutter_zxing (zxing-cpp, on-device)
///  - Web: camera via the vendored @zxing/library
///  - Everything else, or camera missing / denied: a manual input field that
///    also accepts USB "keyboard wedge" scanners (they type code + Enter).
///
/// [onCode] receives every decoded/typed code; de-duplication is the
/// caller's job (see ScanController's debounce).
class CodeScanner extends StatefulWidget {
  const CodeScanner({
    super.key,
    required this.onCode,
    this.active = true,
    this.forceManual = false,
  });

  final ValueChanged<String> onCode;

  /// When false the camera is released (e.g. while a sheet is open).
  final bool active;

  /// Start in manual mode (tests / user preference).
  final bool forceManual;

  /// True where a camera scanner implementation exists.
  static bool get cameraSupported => camera.cameraScanningSupported;

  @override
  State<CodeScanner> createState() => _CodeScannerState();
}

class _CodeScannerState extends State<CodeScanner> {
  late bool _manual = widget.forceManual || !CodeScanner.cameraSupported;
  String? _cameraError;

  void _cameraFailed(String message) {
    if (!mounted) return;
    setState(() {
      _cameraError = message;
      _manual = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final cameraAvailable = CodeScanner.cameraSupported && _cameraError == null;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (_manual)
          ManualCodeInput(onCode: widget.onCode, notice: _cameraError)
        else if (widget.active)
          camera.buildCameraScanner(widget.onCode, _cameraFailed)
        else
          const ColoredBox(color: Colors.black),
        if (cameraAvailable)
          Positioned(
            right: 8,
            top: 8,
            child: IconButton.filledTonal(
              tooltip: _manual ? 'Use camera' : 'Type or scan with a reader',
              icon: Icon(_manual ? Icons.photo_camera : Icons.keyboard),
              onPressed: () => setState(() => _manual = !_manual),
            ),
          ),
      ],
    );
  }
}

/// Text field for typed codes and keyboard-wedge scanners (code + Enter).
class ManualCodeInput extends StatefulWidget {
  const ManualCodeInput({super.key, required this.onCode, this.notice});
  final ValueChanged<String> onCode;
  final String? notice;

  @override
  State<ManualCodeInput> createState() => _ManualCodeInputState();
}

class _ManualCodeInputState extends State<ManualCodeInput> {
  final _controller = TextEditingController();
  final _focus = FocusNode();

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _submit(String v) {
    final code = v.trim();
    if (code.isNotEmpty) widget.onCode(code);
    _controller.clear();
    _focus.requestFocus(); // ready for the next wedge scan
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      // At the top, so nothing jumps when the result card appears below.
      child: Align(
        alignment: Alignment.topCenter,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.qr_code_scanner, size: 56, color: cs.primary),
                const SizedBox(height: 12),
                Text(
                  'Scan or type a code',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 4),
                Text(
                  widget.notice ??
                      'Point a USB barcode scanner at a label, or type the '
                          'number and press Enter.',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodyMedium
                      ?.copyWith(color: cs.onSurfaceVariant),
                ),
                const SizedBox(height: 16),
                TextField(
                  key: const Key('manualCodeField'),
                  controller: _controller,
                  focusNode: _focus,
                  autofocus: true,
                  textInputAction: TextInputAction.done,
                  onSubmitted: _submit,
                  decoration: InputDecoration(
                    labelText: 'Barcode or label code',
                    prefixIcon: const Icon(Icons.keyboard),
                    suffixIcon: IconButton(
                      tooltip: 'Submit',
                      icon: const Icon(Icons.keyboard_return),
                      onPressed: () => _submit(_controller.text),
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
