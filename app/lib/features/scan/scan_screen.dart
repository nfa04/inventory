// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/prefs.dart';
import '../common/location_picker.dart';
import 'code_scanner.dart';
import 'scan_controller.dart';
import 'scan_providers.dart';
import 'scan_sheets.dart';

class ScanScreen extends ConsumerStatefulWidget {
  const ScanScreen({super.key, this.forceManual = false});

  /// Skip the camera (tests / desktop).
  final bool forceManual;

  @override
  ConsumerState<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends ConsumerState<ScanScreen> {
  late final ScanController _c = ref.read(scanControllerProvider);
  bool _flash = false;
  bool _sheetOpen = false;
  String? _lastActiveId;

  @override
  void initState() {
    super.initState();
    _lastActiveId = _c.activeLocation?.id;
    _c.addListener(_onChange);
    if (_c.activeLocation == null) {
      _c.restoreLocation(ref.read(uiPrefsProvider).lastLocationId);
    }
  }

  @override
  void dispose() {
    _c.removeListener(_onChange);
    super.dispose();
  }

  /// Persist the active location whenever it changes.
  void _onChange() {
    final id = _c.activeLocation?.id;
    if (id != _lastActiveId) {
      _lastActiveId = id;
      final prefs = ref.read(uiPrefsProvider);
      prefs.setLastLocationId(id);
      if (id != null) prefs.pushRecentLocation(id);
    }
  }

  void _toast(String text, {SnackBarAction? action, int seconds = 4}) {
    if (!mounted) return;
    final m = ScaffoldMessenger.of(context);
    m.clearSnackBars();
    m.showSnackBar(
      SnackBar(
        content: Text(text),
        action: action,
        duration: Duration(seconds: seconds),
      ),
    );
  }

  Future<T> _withSheet<T>(Future<T> Function() f) async {
    setState(() => _sheetOpen = true);
    _c.paused = true;
    try {
      return await f();
    } finally {
      _c.paused = false;
      if (mounted) setState(() => _sheetOpen = false);
    }
  }

  Future<void> _onCode(String code) async {
    if (_sheetOpen) return;
    await _dispatch(await _c.handleCode(code));
  }

  Future<void> _dispatch(ScanOutcome? o) async {
    if (o == null || !mounted) return;
    switch (o) {
      case ScanIgnored():
        return;
      case LocationActivated(:final path):
        HapticFeedback.mediumImpact();
        setState(() => _flash = true);
        Future.delayed(const Duration(milliseconds: 600), () {
          if (mounted) setState(() => _flash = false);
        });
        _toast('Location: $path', seconds: 2);
      case LocationCodeUnknown(:final code):
        HapticFeedback.heavyImpact();
        _toast('Label $code is not assigned to a location yet.');
      case NeedLocation():
        HapticFeedback.selectionClick();
        final pick = await _withSheet(
          () => showLocationPicker(context, title: 'Where are you putting it?'),
        );
        if (pick?.location == null) {
          _c.cancelPending();
          return;
        }
        await _c.setActiveLocation(pick!.location!);
        await _dispatch(await _c.resumePending());
      case NeedProductDetails(:final barcode, :final lookup):
        final r = await _withSheet(
          () => showQuickAddSheet(context, barcode: barcode, lookup: lookup),
        );
        if (r == null) return;
        await _dispatch(
          await _c.createProductAndApply(
            barcode: barcode,
            name: r.name,
            brand: r.brand,
            imageUrl: r.imageUrl,
            unit: r.unit,
            fromOff: r.fromOff,
          ),
        );
      case NeedExpiry(:final product):
        final r = await _withSheet(
          () => showExpirySheet(context, productName: product.name),
        );
        await _dispatch(await _c.confirmExpiry(product, r.date));
      case ScanApplied(:final message):
        HapticFeedback.lightImpact();
        _toast(
          message,
          action: SnackBarAction(label: 'Undo', onPressed: _undo),
        );
      case NothingToApply(:final message):
        HapticFeedback.heavyImpact();
        _toast(message);
      case ScanFailed(:final message):
        HapticFeedback.heavyImpact();
        _toast(message);
    }
  }

  Future<void> _undo() async {
    if (await _c.undoLast()) _toast('Undone', seconds: 2);
  }

  Future<void> _pickLocation() async {
    final pick = await _withSheet(() => showLocationPicker(context));
    if (pick?.location != null) await _c.setActiveLocation(pick!.location!);
  }

  Future<void> _setQty(double q) async {
    final msg = await _c.setLastQuantity(q);
    if (msg != null) {
      _toast(
        msg,
        action: SnackBarAction(label: 'Undo', onPressed: _undo),
      );
    }
  }

  Future<void> _askQty() async {
    final ctl = TextEditingController(text: _fmt(_c.lastQuantity ?? 1));
    final q = await _withSheet(
      () => showDialog<double>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('How many?'),
          content: TextField(
            controller: ctl,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onSubmitted: (v) =>
                Navigator.pop(ctx, double.tryParse(v.replaceAll(',', '.'))),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(
                ctx,
                double.tryParse(ctl.text.replaceAll(',', '.')),
              ),
              child: const Text('Set'),
            ),
          ],
        ),
      ),
    );
    if (q != null && q >= 1) await _setQty(q);
  }

  static String _fmt(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toString();

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      body: ListenableBuilder(
        listenable: _c,
        builder: (context, _) {
          return Stack(
            fit: StackFit.expand,
            children: [
              CodeScanner(
                onCode: _onCode,
                active: !_sheetOpen,
                forceManual: widget.forceManual,
              ),
              SafeArea(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 560),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _LocationBanner(
                            path: _c.activePath,
                            flash: _flash,
                            onTap: _pickLocation,
                          ),
                          const SizedBox(height: 8),
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: cs.surface.withValues(alpha: 0.85),
                              borderRadius: BorderRadius.circular(24),
                            ),
                            child: SegmentedButton<ScanMode>(
                              key: const Key('scanMode'),
                              showSelectedIcon: false,
                              segments: const [
                                ButtonSegment(
                                  value: ScanMode.add,
                                  icon: Icon(Icons.add),
                                  label: Text('Add'),
                                ),
                                ButtonSegment(
                                  value: ScanMode.remove,
                                  icon: Icon(Icons.remove),
                                  label: Text('Remove'),
                                ),
                                ButtonSegment(
                                  value: ScanMode.move,
                                  icon: Icon(Icons.drive_file_move_outlined),
                                  label: Text('Move here'),
                                ),
                              ],
                              selected: {_c.mode},
                              onSelectionChanged: (s) {
                                HapticFeedback.selectionClick();
                                _c.mode = s.first;
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (_c.lastProduct != null)
                Positioned(
                  left: 12,
                  right: 12,
                  bottom: 12,
                  child: SafeArea(
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 560),
                        child: _LastScanCard(
                          controller: _c,
                          onMinus: () => _setQty((_c.lastQuantity ?? 1) - 1),
                          onPlus: () => _setQty((_c.lastQuantity ?? 1) + 1),
                          onEdit: _askQty,
                          onUndo: _undo,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _LocationBanner extends StatelessWidget {
  const _LocationBanner({
    required this.path,
    required this.flash,
    required this.onTap,
  });
  final String path;
  final bool flash;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final none = path.isEmpty;
    return AnimatedContainer(
      key: const Key('locationBanner'),
      duration: const Duration(milliseconds: 250),
      decoration: BoxDecoration(
        color: flash
            ? cs.primary
            : none
            ? cs.errorContainer.withValues(alpha: 0.92)
            : cs.primaryContainer.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(20),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            children: [
              Icon(
                none ? Icons.location_off_outlined : Icons.place,
                color: flash
                    ? cs.onPrimary
                    : none
                    ? cs.onErrorContainer
                    : cs.onPrimaryContainer,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  none ? 'Choose a location (or scan its label)' : path,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: flash
                        ? cs.onPrimary
                        : none
                        ? cs.onErrorContainer
                        : cs.onPrimaryContainer,
                  ),
                ),
              ),
              Icon(
                Icons.arrow_drop_down,
                color: none ? cs.onErrorContainer : cs.onPrimaryContainer,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LastScanCard extends StatelessWidget {
  const _LastScanCard({
    required this.controller,
    required this.onMinus,
    required this.onPlus,
    required this.onEdit,
    required this.onUndo,
  });
  final ScanController controller;
  final VoidCallback onMinus;
  final VoidCallback onPlus;
  final VoidCallback onEdit;
  final VoidCallback onUndo;

  @override
  Widget build(BuildContext context) {
    final p = controller.lastProduct!;
    final stepper = controller.lastMode != ScanMode.move;
    return Card(
      elevation: 3,
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Last scan',
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                  Text(
                    p.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ],
              ),
            ),
            if (stepper) ...[
              IconButton(
                key: const Key('lastMinus'),
                tooltip: 'One less',
                icon: const Icon(Icons.remove_circle_outline),
                onPressed: (controller.lastQuantity ?? 1) <= 1 ? null : onMinus,
              ),
              GestureDetector(
                key: const Key('lastQty'),
                onLongPress: onEdit,
                onTap: onEdit,
                child: Tooltip(
                  message: 'Tap to set the count',
                  child: Text(
                    _ScanScreenState._fmt(controller.lastQuantity ?? 1),
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                ),
              ),
              IconButton(
                key: const Key('lastPlus'),
                tooltip: 'One more',
                icon: const Icon(Icons.add_circle_outline),
                onPressed: onPlus,
              ),
            ],
            TextButton(onPressed: onUndo, child: const Text('Undo')),
          ],
        ),
      ),
    );
  }
}
