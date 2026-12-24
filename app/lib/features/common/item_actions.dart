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

/// How long an Undo is offered, and how close taps must be to share it.
const _undoTime = Duration(seconds: 5);

/// Consecutive quantity changes of one item that share a single Undo.
class _Burst {
  _Burst(this.itemId, this.messenger);
  final String itemId;
  final ScaffoldMessengerState messenger;
  DateTime last = DateTime.now();
  double delta = 0;
  final adjustments = <AppliedAdjustment>[];
}

/// Stock changes with one consistent feedback: one message, one Undo.
class ItemActions {
  ItemActions(this._repo);
  final ItemRepo _repo;
  _Burst? _burst;

  /// Where the current Undo message is. Pages and tabs have separate
  /// messengers, and only one Undo may be offered at a time.
  ScaffoldMessengerState? _undoAt;
  Future<void> _queue = Future.value();

  /// Changes the displayed quantity by [delta] (never below zero). Quick
  /// repeated taps are applied in order and undone together.
  Future<void> adjust(BuildContext context, ItemView v, double delta) =>
      _change(ScaffoldMessenger.of(context), v, (shown) => shown + delta);

  /// [messenger] is passed in because the row may be gone (0 left) once the
  /// change is applied. [target] gets the quantity at that moment.
  Future<void> _change(
    ScaffoldMessengerState messenger,
    ItemView v,
    double Function(double shown) target,
  ) {
    return _queue = _queue.then(
      (_) => guarded(messenger, () => _apply(messenger, v, target)),
    );
  }

  Future<void> _apply(
    ScaffoldMessengerState messenger,
    ItemView v,
    double Function(double shown) targetOf,
  ) async {
    final id = v.item.id;
    final raw = (await _repo.getById(id))?.quantity ?? 0;
    final shown = math.max(0.0, raw);
    final target = math.max(0.0, targetOf(shown));
    if (target == shown) return;
    final token = await _repo.adjust(id, target - raw);

    var burst = _burst;
    final now = DateTime.now();
    if (burst == null ||
        burst.itemId != id ||
        burst.messenger != messenger ||
        now.difference(burst.last) > _undoTime) {
      burst = _Burst(id, messenger);
    }
    burst
      ..last = now
      ..delta += target - shown
      ..adjustments.addAll(token.adjustments);

    showUndo(
      messenger,
      burst.delta == 0
          ? '${v.product.name}: unchanged'
          : '${burst.delta < 0 ? '−' : '+'}'
                '${qtyText(burst.delta.abs(), v.item.unit)} ${v.product.name}',
      UndoToken(itemId: id, adjustments: List.of(burst.adjustments)),
    );
    _burst = burst; // showUndo ended it; it goes on for the next tap
  }

  /// Asks for the exact quantity.
  Future<void> setQuantity(BuildContext context, ItemView v) async {
    final messenger = ScaffoldMessenger.of(context);
    final q = await askQuantity(
      context,
      title: 'How many are there?',
      initial: v.quantity,
    );
    if (q != null) await _change(messenger, v, (_) => q);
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

  /// Shows [text] with an Undo for [token], replacing any earlier one
  /// (wherever it is shown).
  void showUndo(
    ScaffoldMessengerState messenger,
    String text,
    UndoToken token,
  ) {
    _burst = null;
    final old = _undoAt;
    if (old != null && old != messenger && old.mounted) {
      old.removeCurrentSnackBar();
    }
    _undoAt = messenger;
    messenger.removeCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(text),
        persist: false,
        duration: _undoTime,
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () {
            _burst = null;
            _queue = _queue.then(
              (_) => guarded(messenger, () => _repo.undo(token)),
            );
          },
        ),
      ),
    );
  }
}

final itemActionsProvider = Provider<ItemActions>(
  (ref) => ItemActions(ref.watch(itemRepoProvider)),
);
