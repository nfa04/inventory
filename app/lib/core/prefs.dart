// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// When the scan session asks for an expiry date after an "add" scan.
enum ExpiryPromptMode {
  always('Always ask'),
  newProducts('Only for new products'),
  never('Never ask');

  const ExpiryPromptMode(this.label);
  final String label;
}

/// Order of the inventory list.
enum ItemSort {
  name('Name'),
  expiry('Expiry date'),
  quantity('Quantity'),
  location('Location');

  const ItemSort(this.label);
  final String label;
}

/// UI preferences persisted in shared_preferences.
class UiPrefs {
  UiPrefs(this._p);
  final SharedPreferences _p;

  static const _kTheme = 'ui.themeMode';
  static const _kExpiry = 'ui.expiryPrompt';
  static const _kLastLocation = 'ui.lastLocationId';
  static const _kRecent = 'ui.recentLocationIds';
  static const _kSort = 'ui.inventorySort';
  static const _kSortDesc = 'ui.inventorySortDescending';
  static const _kGroup = 'ui.inventoryGroup';

  ItemSort get inventorySort => ItemSort.values.firstWhere(
    (s) => s.name == _p.getString(_kSort),
    orElse: () => ItemSort.name,
  );
  bool get inventorySortDescending => _p.getBool(_kSortDesc) ?? false;
  bool get inventoryGrouped => _p.getBool(_kGroup) ?? false;
  Future<void> setInventoryView(
    ItemSort sort, {
    required bool descending,
    required bool grouped,
  }) async {
    await _p.setString(_kSort, sort.name);
    await _p.setBool(_kSortDesc, descending);
    await _p.setBool(_kGroup, grouped);
  }

  ThemeMode get themeMode => ThemeMode.values.firstWhere(
    (m) => m.name == _p.getString(_kTheme),
    orElse: () => ThemeMode.system,
  );
  Future<void> setThemeMode(ThemeMode m) => _p.setString(_kTheme, m.name);

  ExpiryPromptMode get expiryPrompt => ExpiryPromptMode.values.firstWhere(
    (m) => m.name == _p.getString(_kExpiry),
    orElse: () => ExpiryPromptMode.newProducts,
  );
  Future<void> setExpiryPrompt(ExpiryPromptMode m) =>
      _p.setString(_kExpiry, m.name);

  String? get lastLocationId => _p.getString(_kLastLocation);
  Future<void> setLastLocationId(String? id) =>
      id == null ? _p.remove(_kLastLocation) : _p.setString(_kLastLocation, id);

  /// Most recently used location ids, newest first (max 6).
  List<String> get recentLocationIds =>
      _p.getStringList(_kRecent) ?? const <String>[];
  Future<void> pushRecentLocation(String id) {
    final l = [id, ...recentLocationIds.where((e) => e != id)];
    return _p.setStringList(_kRecent, l.take(6).toList());
  }
}

/// Must be overridden in `main()` (and in tests) with a loaded instance.
final sharedPreferencesProvider = Provider<SharedPreferences>(
  (ref) => throw UnimplementedError('sharedPreferencesProvider not overridden'),
);

final uiPrefsProvider = Provider<UiPrefs>(
  (ref) => UiPrefs(ref.watch(sharedPreferencesProvider)),
);

class ThemeModeController extends Notifier<ThemeMode> {
  @override
  ThemeMode build() => ref.read(uiPrefsProvider).themeMode;
  Future<void> set(ThemeMode m) async {
    state = m;
    await ref.read(uiPrefsProvider).setThemeMode(m);
  }
}

final themeModeProvider = NotifierProvider<ThemeModeController, ThemeMode>(
  ThemeModeController.new,
);

class ExpiryPromptController extends Notifier<ExpiryPromptMode> {
  @override
  ExpiryPromptMode build() => ref.read(uiPrefsProvider).expiryPrompt;
  Future<void> set(ExpiryPromptMode m) async {
    state = m;
    await ref.read(uiPrefsProvider).setExpiryPrompt(m);
  }
}

final expiryPromptProvider =
    NotifierProvider<ExpiryPromptController, ExpiryPromptMode>(
      ExpiryPromptController.new,
    );
