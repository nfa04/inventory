// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/foundation.dart';

import '../../core/label_codes.dart';
import '../../core/models.dart';
import '../../core/prefs.dart';
import '../../data/db/database.dart';
import '../../data/repos/item_repo.dart';
import '../../data/repos/location_repo.dart';
import '../../data/repos/product_repo.dart';
import '../../data/repos/repo_support.dart';

enum ScanMode {
  add('Add'),
  remove('Remove'),
  move('Move here');

  const ScanMode(this.label);
  final String label;
}

/// Result of feeding one scanned code to [ScanController.handleCode].
sealed class ScanOutcome {
  const ScanOutcome();
}

/// Same code seen again within the debounce window (or a sheet is open).
class ScanIgnored extends ScanOutcome {
  const ScanIgnored();
}

/// A location label was scanned: it is now the active location.
class LocationActivated extends ScanOutcome {
  const LocationActivated(this.location, this.path);
  final Location location;
  final String path;
}

/// A generated label (`INVLOC:...`) that no location owns (yet).
class LocationCodeUnknown extends ScanOutcome {
  const LocationCodeUnknown(this.code);
  final String code;
}

/// A product was scanned but no location is active. The UI asks for one,
/// calls [ScanController.setActiveLocation], then
/// [ScanController.resumePending].
class NeedLocation extends ScanOutcome {
  const NeedLocation(this.code);
  final String code;
}

/// Unknown barcode: show the quick-add sheet. [lookup] is prefill data from
/// the server/Open Food Facts, or null (offline / not found).
class NeedProductDetails extends ScanOutcome {
  const NeedProductDetails(this.barcode, this.lookup);
  final String barcode;
  final ProductLookupData? lookup;
}

/// Ask for an expiry date, then call [ScanController.confirmExpiry].
class NeedExpiry extends ScanOutcome {
  const NeedExpiry(this.product, {required this.isNewProduct});
  final Product product;
  final bool isNewProduct;
}

/// A stock change was applied (undoable via [ScanController.undoLast]).
class ScanApplied extends ScanOutcome {
  const ScanApplied({
    required this.message,
    required this.product,
    required this.mode,
    required this.quantity,
  });

  /// e.g. "+1 Tomatoes (3)".
  final String message;
  final Product product;
  final ScanMode mode;

  /// Count of the last scan (what the stepper shows).
  final double quantity;
}

/// Nothing to do, e.g. removing something that is not in stock here.
class NothingToApply extends ScanOutcome {
  const NothingToApply(this.message);
  final String message;
}

class ScanFailed extends ScanOutcome {
  const ScanFailed(this.message);
  final String message;
}

class _Last {
  _Last(
    this.product,
    this.mode,
    this.itemId,
    this.qty,
    this.location,
    this.path,
  );
  final Product product;
  final ScanMode mode;
  final String itemId;
  double qty;

  /// Where it happened: the active location may change afterwards.
  final Location location;
  final String path;

  /// Quantity of the affected item after the scan.
  double total = 0;
  final tokens = <UndoToken>[];
}

/// Scan-session logic with no widgets in it: resolves a scanned code
/// (location label / known product / unknown barcode) and applies it to the
/// inventory through the repositories.
class ScanController extends ChangeNotifier {
  ScanController({
    required this.locations,
    required this.products,
    required this.items,
    this.expiryMode = ExpiryPromptMode.newProducts,
    this.debounce = const Duration(milliseconds: 1500),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final LocationRepo locations;
  final ProductRepo products;
  final ItemRepo items;
  final Duration debounce;
  final DateTime Function() _now;
  ExpiryPromptMode expiryMode;

  ScanMode _mode = ScanMode.add;
  ScanMode get mode => _mode;
  set mode(ScanMode m) {
    if (m == _mode) return;
    _mode = m;
    notifyListeners();
  }

  Location? _active;
  String _activePath = '';
  Location? get activeLocation => _active;

  /// "Kitchen › Pantry › Shelf 2" ('' when none is active).
  String get activePath => _activePath;

  String? _lastCode;
  DateTime? _lastAt;
  String? _pendingCode;
  _Last? _last;

  /// Product / mode / count of the last applied scan, for the stepper.
  Product? get lastProduct => _last?.product;
  ScanMode? get lastMode => _last?.mode;
  double? get lastQuantity => _last?.qty;
  double? get lastTotal => _last?.total;
  String? get lastPath => _last?.path;
  bool get canUndo => _last != null && _last!.tokens.isNotEmpty;

  /// True while a sheet / dialog is open: scans are dropped meanwhile.
  bool paused = false;

  Future<void> setActiveLocation(Location l) async {
    _active = l;
    _activePath = await locations.pathOf(l.id);
    notifyListeners();
  }

  /// Restores a remembered location id (ignored if it no longer exists).
  Future<void> restoreLocation(String? id) async {
    if (id == null) return;
    final l = await locations.getById(id);
    if (l != null && l.deletedAt == null) await setActiveLocation(l);
  }

  void clearActiveLocation() {
    _active = null;
    _activePath = '';
    notifyListeners();
  }

  bool _shouldPromptExpiry(bool isNew) => switch (expiryMode) {
    ExpiryPromptMode.always => true,
    ExpiryPromptMode.newProducts => isNew,
    ExpiryPromptMode.never => false,
  };

  /// Feeds one scanned/typed code. [force] bypasses the debounce and pause
  /// (used to replay a code after the user picked a location).
  Future<ScanOutcome> handleCode(String code, {bool force = false}) async {
    final c = code.trim();
    if (c.isEmpty) return const ScanIgnored();
    if (!force) {
      if (paused) return const ScanIgnored();
      final t = _now();
      if (c == _lastCode &&
          _lastAt != null &&
          t.difference(_lastAt!) < debounce) {
        return const ScanIgnored();
      }
      _lastCode = c;
      _lastAt = t;
    }
    try {
      final loc = await locations.findByCode(c);
      if (loc != null) {
        await setActiveLocation(loc);
        return LocationActivated(loc, _activePath);
      }
      if (isGeneratedLocationCode(c)) return LocationCodeUnknown(c);
      if (_active == null) {
        _pendingCode = c;
        return NeedLocation(c);
      }
      if (_mode != ScanMode.add && await products.findByBarcode(c) == null) {
        // Only adding may create products; nothing to remove or move here.
        return NothingToApply('$c is not in your inventory');
      }
      final res = await products.resolveBarcode(c);
      if (res == null || !res.isKnownLocally) {
        return NeedProductDetails(c, res?.lookup);
      }
      return await _apply(res.local!, isNew: false);
    } on RepoException catch (e) {
      return ScanFailed(e.message);
    }
  }

  /// Replays the code that was waiting for a location (see [NeedLocation]).
  Future<ScanOutcome?> resumePending() async {
    final c = _pendingCode;
    if (c == null || _active == null) return null;
    _pendingCode = null;
    return handleCode(c, force: true);
  }

  void cancelPending() => _pendingCode = null;

  /// After the quick-add sheet: creates the product and applies the scan.
  Future<ScanOutcome> createProductAndApply({
    required String barcode,
    required String name,
    String? brand,
    String? imageUrl,
    String unit = 'pcs',
    bool fromOff = false,
  }) async {
    try {
      final p = await products.create(
        name: name,
        barcode: barcode,
        brand: brand,
        imageUrl: imageUrl,
        defaultUnit: unit,
        source: fromOff ? 'off' : 'manual',
      );
      return await _apply(p, isNew: true);
    } on RepoException catch (e) {
      return ScanFailed(e.message);
    }
  }

  /// After the expiry sheet. [expiresOn] null = skipped.
  Future<ScanOutcome> confirmExpiry(
    Product product,
    DateTime? expiresOn,
  ) async {
    try {
      return await _apply(
        product,
        isNew: false,
        expiresOn: expiresOn,
        skipPrompt: true,
      );
    } on RepoException catch (e) {
      return ScanFailed(e.message);
    }
  }

  Future<ScanOutcome> _apply(
    Product product, {
    required bool isNew,
    DateTime? expiresOn,
    bool skipPrompt = false,
  }) async {
    final loc = _active;
    if (loc == null) return const ScanFailed('No active location');
    final path = _activePath;
    switch (_mode) {
      case ScanMode.add:
        if (!skipPrompt && _shouldPromptExpiry(isNew)) {
          return NeedExpiry(product, isNewProduct: isNew);
        }
        final t = await items.addOne(product.id, loc.id, expiresOn: expiresOn);
        return _record(product, ScanMode.add, t, 1, loc, path);
      case ScanMode.remove:
        final t = await items.removeOne(product.id, loc.id);
        if (t == null) {
          return NothingToApply('No ${product.name} in $path');
        }
        return _record(product, ScanMode.remove, t, 1, loc, path);
      case ScanMode.move:
        final src = await _moveCandidate(product, loc.id);
        if (src == null) {
          return NothingToApply('No ${product.name} elsewhere to move here');
        }
        final t = await items.moveItem(
          src.item.id,
          loc.id,
          qty: src.quantity < 1 ? src.quantity : 1,
        );
        return _record(product, ScanMode.move, t, 1, loc, path);
    }
  }

  /// In-stock item of [product] outside [locationId], earliest expiry first.
  Future<ItemView?> _moveCandidate(Product product, String locationId) async {
    final all = await items
        .watchItems(search: product.barcode ?? product.name)
        .first;
    final c = all
        .where(
          (v) => v.product.id == product.id && v.item.locationId != locationId,
        )
        .toList();
    if (c.isEmpty) return null;
    c.sort((a, b) {
      final x = a.item.expiresOn, y = b.item.expiresOn;
      if (x == y) return 0;
      if (x == null) return 1;
      if (y == null) return -1;
      return x.compareTo(y);
    });
    return c.first;
  }

  Future<ScanOutcome> _record(
    Product product,
    ScanMode mode,
    UndoToken token,
    double qty,
    Location location,
    String path,
  ) async {
    final last = _Last(product, mode, token.itemId, qty, location, path)
      ..tokens.add(token);
    final message = await _message(last);
    _last = last;
    notifyListeners();
    return ScanApplied(
      message: message,
      product: product,
      mode: mode,
      quantity: qty,
    );
  }

  Future<String> _message(_Last l) async {
    final n = _fmt(l.qty);
    final raw = (await items.getById(l.itemId))?.quantity ?? 0;
    final now = l.total = raw < 0 ? 0 : raw;
    return switch (l.mode) {
      ScanMode.add => '+$n ${l.product.name} (${_fmt(now)})',
      ScanMode.remove => '−$n ${l.product.name} (${_fmt(now)})',
      ScanMode.move => 'Moved ${l.product.name} to ${l.location.name}',
    };
  }

  static String _fmt(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toString();

  /// Sets the count of the last add/remove scan (e.g. 6 for a six-pack).
  /// Returns the new snackbar message, or null if not applicable.
  Future<String?> setLastQuantity(double qty) async {
    final l = _last;
    if (l == null || l.mode == ScanMode.move || qty < 1) return null;
    final diff = qty - l.qty;
    if (diff == 0) return _message(l);
    var applied = qty;
    try {
      if (l.mode == ScanMode.add) {
        l.tokens.add(await items.adjust(l.itemId, diff));
      } else if (diff > 0) {
        final t = await items.removeOne(l.product.id, l.location.id, qty: diff);
        if (t == null) return null;
        l.tokens.add(t);
        // Fewer than asked for may have been left.
        applied = l.qty - t.adjustments.fold(0, (s, a) => s + a.delta);
      } else {
        l.tokens.add(await items.adjust(l.itemId, -diff));
      }
    } on RepoException {
      return null;
    }
    l.qty = applied;
    final message = await _message(l);
    notifyListeners();
    return message;
  }

  /// Reverts the last scan completely (including quantity changes).
  Future<bool> undoLast() async {
    final l = _last;
    if (l == null || l.tokens.isEmpty) return false;
    for (final t in l.tokens.reversed) {
      await items.undo(t);
    }
    _last = null;
    notifyListeners();
    return true;
  }
}
