// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';

/// Space a bottom sheet leaves free: for the keyboard, or the system bar.
double sheetBottom(BuildContext context) =>
    MediaQuery.viewInsetsOf(context).bottom +
    MediaQuery.paddingOf(context).bottom;

/// "3", "1.5 kg"; the default unit (pcs) is not shown.
String qtyText(double q, [String unit = '']) {
  final s = q == q.roundToDouble() ? q.toInt().toString() : q.toString();
  return unit.isEmpty || unit == 'pcs' ? s : '$s $unit';
}

/// True for weights and volumes, which are not counted one by one.
bool isMeasuredUnit(String unit) => const {'g', 'kg', 'ml', 'l'}.contains(unit);

/// Parses a typed amount; accepts a decimal comma. Null if not a number.
double? parseQty(String text) {
  final n = double.tryParse(text.trim().replaceAll(',', '.'));
  return n == null || !n.isFinite ? null : n;
}

/// Asks for an amount between [min] and [max]. Null when cancelled.
Future<double?> askQuantity(
  BuildContext context, {
  required String title,
  required double initial,
  String action = 'Set',
  double min = 0,
  double? max,
}) {
  return showDialog<double>(
    context: context,
    builder: (_) => _TextDialog<double>(
      title: title,
      initial: qtyText(initial),
      label: 'Quantity',
      action: action,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      helper: max == null ? null : 'Up to ${qtyText(max)}',
      parse: (v) => parseQty(v) ?? -1,
      validate: (v) {
        final n = parseQty(v);
        if (n == null) return 'Enter a number';
        if (n < min || n < 0) return 'Enter at least ${qtyText(min)}';
        if (max != null && n > max) return 'Enter at most ${qtyText(max)}';
        return null;
      },
    ),
  );
}

/// Asks for text. With [required], empty input is refused.
Future<String?> askText(
  BuildContext context, {
  required String title,
  required String label,
  String initial = '',
  int maxLines = 1,
  bool required = false,
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _TextDialog<String>(
      title: title,
      initial: initial,
      label: label,
      action: 'Save',
      maxLines: maxLines,
      parse: (v) => v.trim(),
      validate: (v) => required && v.trim().isEmpty
          ? 'Enter a ${label.toLowerCase()}'
          : null,
    ),
  );
}

/// Confirms a destructive action.
Future<bool> confirmDelete(
  BuildContext context, {
  required String title,
  required String message,
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('confirmDelete'),
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(ctx).colorScheme.error,
            foregroundColor: Theme.of(ctx).colorScheme.onError,
          ),
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Delete'),
        ),
      ],
    ),
  );
  return ok ?? false;
}

class _TextDialog<T> extends StatefulWidget {
  const _TextDialog({
    required this.title,
    required this.initial,
    required this.label,
    required this.action,
    required this.parse,
    required this.validate,
    this.helper,
    this.keyboardType,
    this.maxLines = 1,
  });
  final String title;
  final String initial;
  final String label;
  final String action;
  final String? helper;
  final TextInputType? keyboardType;
  final int maxLines;
  final T Function(String) parse;
  final String? Function(String) validate;

  @override
  State<_TextDialog<T>> createState() => _TextDialogState<T>();
}

class _TextDialogState<T> extends State<_TextDialog<T>> {
  final _form = GlobalKey<FormState>();
  late final _c = TextEditingController(text: widget.initial)
    ..selection = TextSelection(
      baseOffset: 0,
      extentOffset: widget.initial.length,
    );

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _submit() {
    if (_form.currentState!.validate()) {
      Navigator.pop(context, widget.parse(_c.text));
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: Form(
        key: _form,
        child: TextFormField(
          key: const Key('dialogField'),
          controller: _c,
          autofocus: true,
          maxLines: widget.maxLines,
          keyboardType: widget.keyboardType,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            labelText: widget.label,
            helperText: widget.helper,
          ),
          validator: (v) => widget.validate(v ?? ''),
          onFieldSubmitted: (_) => _submit(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('dialogConfirm'),
          onPressed: _submit,
          child: Text(widget.action),
        ),
      ],
    );
  }
}
