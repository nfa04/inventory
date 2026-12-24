// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../data/repos/item_repo.dart';
import 'dialogs.dart';
import 'errors.dart';
import 'location_picker.dart';

/// Runs [f] and shows a friendly message if it fails.
Future<void> guarded(
  ScaffoldMessengerState messenger,
  Future<void> Function() f,
) async {
  try {
    await f();
  } catch (e) {
    messenger.clearSnackBars();
    messenger.showSnackBar(SnackBar(content: Text(friendlyError(e))));
  }
}

/// Consecutive quantity changes of one item that share a single Undo.
class _Burst {
  _Burst(this.itemId);
  final String itemId;
  double delta = 0;
  final adjustments = <AppliedAdjustment>[];
}

/// Stock changes with one consistent feedback: one message, one Undo.
class ItemActions {
  ItemActions(this._repo);
  final ItemRepo _repo;
  _Burst? _burst;
  Future<void> _queue = Future.value();

  /// Changes the displayed quantity by [delta] (never below zero). Quick
  /// repeated taps are applied in order and undone together.
  Future<void> adjust(BuildContext context, ItemView v, double delta) {
    // Captured now: the row may be gone (0 left) once the change is applied.
    final messenger = ScaffoldMessenger.of(context);
    return _queue = _queue.then(
      (_) => guarded(messenger, () => _adjust(messenger, v, delta)),
    );
  }

  Future<void> _adjust(
    ScaffoldMessengerState messenger,
    ItemView v,
    double delta,
  ) async {
    final id = v.item.id;
    final raw = (await _repo.getById(id))?.quantity ?? 0;
    final shown = math.max(0.0, raw);
    final target = math.max(0.0, shown + delta);
    if (target == shown) return;
    final token = await _repo.adjust(id, target - raw);

    var burst = _burst;
    if (burst == null || burst.itemId != id) burst = _burst = _Burst(id);
    burst.delta += target - shown;
    burst.adjustments.addAll(token.adjustments);

    final sign = burst.delta < 0 ? '−' : '+';
    final b = burst;
    showUndo(
      messenger,
      burst.delta == 0
          ? '${v.product.name}: unchanged'
          : '$sign${qtyText(burst.delta.abs(), v.item.unit)} ${v.product.name}',
      UndoToken(itemId: id, adjustments: List.of(burst.adjustments)),
      onClosed: () {
        if (identical(_burst, b)) _burst = null;
      },
    );
  }

  /// Asks for the exact quantity.
  Future<void> setQuantity(BuildContext context, ItemView v) async {
    final q = await askQuantity(
      context,
      title: 'How many are there?',
      initial: v.quantity,
    );
    if (q != null && context.mounted) await adjust(context, v, q - v.quantity);
  }

  /// Asks where to (and how many), then moves.
  Future<void> move(BuildContext context, ItemView v) async {
    final messenger = ScaffoldMessenger.of(context);
    final pick = await showLocationPicker(
      context,
      title: 'Move to…',
      hideIds: {v.item.locationId},
    );
    final target = pick?.location;
    if (target == null || !context.mounted) return;
    double? qty;
    if (v.quantity > 1) {
      qty = await askQuantity(
        context,
        title: 'How many to move?',
        initial: v.quantity,
        action: 'Move',
        min: 0.001,
        max: v.quantity,
      );
      if (qty == null) return;
    }
    await guarded(messenger, () async {
      final t = await _repo.moveItem(v.item.id, target.id, qty: qty);
      showUndo(messenger, 'Moved ${v.product.name} to ${target.name}', t);
    });
  }

  /// Shows [text] with an Undo for [token], replacing any earlier message.
  void showUndo(
    ScaffoldMessengerState messenger,
    String text,
    UndoToken token, {
    VoidCallback? onClosed,
  }) {
    messenger.removeCurrentSnackBar();
    messenger
        .showSnackBar(
          SnackBar(
            content: Text(text),
            persist: false,
            duration: const Duration(seconds: 5),
            action: SnackBarAction(
              label: 'Undo',
              onPressed: () {
                _burst = null;
                guarded(messenger, () => _repo.undo(token));
              },
            ),
          ),
        )
        .closed
        .then((reason) {
          // "remove" = replaced by the next message of the same burst.
          if (reason != SnackBarClosedReason.remove) onClosed?.call();
        });
  }
}

final itemActionsProvider = Provider<ItemActions>(
  (ref) => ItemActions(ref.watch(itemRepoProvider)),
);
