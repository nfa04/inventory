// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/prefs.dart';
import '../common/app_bar_actions.dart';
import '../common/dialogs.dart';
import '../common/location_picker.dart';
import '../common/product_image.dart';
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

  /// False while another tab or page covers this one: the camera is released
  /// and nothing may be scanned.
  bool _visible = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.valuesOf(context).enabled;
  }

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
    if (_sheetOpen || !_visible) return;
    await _dispatch(await _c.handleCode(code));
  }

  Future<void> _dispatch(ScanOutcome? o) async {
    if (o == null || !mounted) return;
    switch (o) {
      case ScanIgnored():
        return;
      case LocationActivated():
        HapticFeedback.mediumImpact();
        setState(() => _flash = true);
        Future.delayed(const Duration(milliseconds: 600), () {
          if (mounted) setState(() => _flash = false);
        });
      case LocationCodeUnknown(:final code):
        HapticFeedback.heavyImpact();
        _toast('Label $code is not assigned to a location yet.');
      case NeedLocation():
        HapticFeedback.selectionClick();
        final pick = await _withSheet(
          () => showLocationPicker(context, title: _bannerLabel(_c.mode)),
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
      case ScanApplied():
        // The card at the bottom shows the result and its Undo.
        HapticFeedback.lightImpact();
        ScaffoldMessenger.of(context).clearSnackBars();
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

  Future<void> _setQty(double q) => _c.setLastQuantity(q);

  Future<void> _askQty() async {
    final q = await _withSheet(
      () => askQuantity(
        context,
        title: 'How many?',
        initial: _c.lastQuantity ?? 1,
        min: 1,
      ),
    );
    if (q != null) await _setQty(q);
  }

  @override
  Widget build(BuildContext context) {
    Widget centered(Widget child) => Center(
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: child,
        ),
      ),
    );
    return Scaffold(
      appBar: AppBar(
        title: const Text('Scan'),
        actions: appBarActions(context),
      ),
      body: ListenableBuilder(
        listenable: _c,
        builder: (context, _) => Column(
          children: [
            centered(
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SegmentedButton<ScanMode>(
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
                        label: Text('Move'),
                      ),
                    ],
                    selected: {_c.mode},
                    onSelectionChanged: (s) {
                      HapticFeedback.selectionClick();
                      _c.mode = s.first;
                    },
                  ),
                  const SizedBox(height: 8),
                  _LocationBanner(
                    label: _bannerLabel(_c.mode),
                    path: _c.activePath,
                    flash: _flash,
                    onTap: _pickLocation,
                  ),
                ],
              ),
            ),
            Expanded(
              child: CodeScanner(
                onCode: _onCode,
                active: !_sheetOpen && _visible,
                forceManual: widget.forceManual,
              ),
            ),
            if (_c.lastProduct != null)
              centered(
                _LastScanCard(
                  controller: _c,
                  onMinus: () => _setQty((_c.lastQuantity ?? 1) - 1),
                  onPlus: () => _setQty((_c.lastQuantity ?? 1) + 1),
                  onEdit: _askQty,
                  onUndo: _undo,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

String _bannerLabel(ScanMode m) => switch (m) {
  ScanMode.add => 'Adding to',
  ScanMode.remove => 'Removing from',
  ScanMode.move => 'Moving to',
};

class _LocationBanner extends StatelessWidget {
  const _LocationBanner({
    required this.label,
    required this.path,
    required this.flash,
    required this.onTap,
  });
  final String label;
  final String path;
  final bool flash;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final none = path.isEmpty;
    final (bg, fg) = flash
        ? (cs.primary, cs.onPrimary)
        : none
        ? (cs.tertiaryContainer, cs.onTertiaryContainer)
        : (cs.primaryContainer, cs.onPrimaryContainer);
    return Material(
      key: const Key('locationBanner'),
      color: bg,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              Icon(
                none ? Icons.add_location_alt_outlined : Icons.place,
                color: fg,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label, style: tt.labelMedium?.copyWith(color: fg)),
                    Text(
                      none ? 'Choose a place or scan its label' : path,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: tt.titleMedium?.copyWith(color: fg),
                    ),
                  ],
                ),
              ),
              Icon(Icons.arrow_drop_down, color: fg),
            ],
          ),
        ),
      ),
    );
  }
}

/// Result of the last scan: the only success feedback, with its Undo.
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
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final p = controller.lastProduct!;
    final qty = controller.lastQuantity ?? 1;
    final what = switch (controller.lastMode!) {
      ScanMode.add => 'Added to',
      ScanMode.remove => 'Removed from',
      ScanMode.move => 'Moved to',
    };
    return Card(
      key: const Key('lastScanCard'),
      color: cs.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 8, 4),
        child: Column(
          children: [
            Semantics(
              liveRegion: true,
              child: Row(
                children: [
                  ProductImage(url: p.imageUrl, size: 44),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          p.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: tt.titleMedium,
                        ),
                        Text(
                          '$what ${controller.lastPath} · '
                          'now ${qtyText(controller.lastTotal ?? 0)}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: tt.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Row(
              children: [
                TextButton.icon(
                  key: const Key('undoScan'),
                  onPressed: onUndo,
                  icon: const Icon(Icons.undo),
                  label: const Text('Undo'),
                ),
                const Spacer(),
                if (controller.lastMode != ScanMode.move) ...[
                  IconButton(
                    key: const Key('lastMinus'),
                    tooltip: 'One less',
                    icon: const Icon(Icons.remove),
                    onPressed: qty <= 1 ? null : onMinus,
                  ),
                  TextButton(
                    key: const Key('lastQty'),
                    onPressed: onEdit,
                    child: Text(
                      '${controller.lastMode == ScanMode.add ? '+' : '−'}'
                      '${qtyText(qty)}',
                      semanticsLabel: 'Count ${qtyText(qty)}, tap to change',
                      style: tt.titleLarge,
                    ),
                  ),
                  IconButton(
                    key: const Key('lastPlus'),
                    tooltip: 'One more',
                    icon: const Icon(Icons.add),
                    onPressed: onPlus,
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
