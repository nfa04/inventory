// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

enum ExpiryUrgency { expired, soon, week, later }

ExpiryUrgency expiryUrgency(int days) {
  if (days < 0) return ExpiryUrgency.expired;
  if (days <= 3) return ExpiryUrgency.soon;
  if (days <= 7) return ExpiryUrgency.week;
  return ExpiryUrgency.later;
}

String expiryLabel(int days) {
  if (days < -1) return 'Expired ${-days} d ago';
  if (days == -1) return 'Expired yesterday';
  if (days == 0) return 'Expires today';
  if (days == 1) return 'Tomorrow';
  return 'In $days d';
}

final _dateFmt = DateFormat.yMMMd();
String formatDate(DateTime d) => _dateFmt.format(d);

/// Tonal chip colored by urgency (error / tertiary / neutral containers).
class ExpiryChip extends StatelessWidget {
  const ExpiryChip({super.key, required this.days});
  final int days;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final (bg, fg, icon) = switch (expiryUrgency(days)) {
      ExpiryUrgency.expired => (
        cs.errorContainer,
        cs.onErrorContainer,
        Icons.warning_amber_rounded,
      ),
      ExpiryUrgency.soon => (
        cs.errorContainer.withValues(alpha: 0.6),
        cs.onErrorContainer,
        Icons.schedule,
      ),
      ExpiryUrgency.week => (
        cs.tertiaryContainer,
        cs.onTertiaryContainer,
        Icons.schedule,
      ),
      ExpiryUrgency.later => (
        cs.surfaceContainerHighest,
        cs.onSurfaceVariant,
        Icons.event,
      ),
    };
    return Chip(
      key: const Key('expiryChip'),
      avatar: Icon(icon, size: 16, color: fg),
      label: Text(expiryLabel(days)),
      labelStyle: Theme.of(context).textTheme.labelMedium?.copyWith(color: fg),
      backgroundColor: bg,
      side: BorderSide.none,
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
  }
}

/// +3d / +1w / +1m / +6m presets relative to [from].
DateTime addDays(DateTime from, int days) =>
    DateTime(from.year, from.month, from.day + days);
DateTime addMonths(DateTime from, int months) =>
    DateTime(from.year, from.month + months, from.day);

/// Quick expiry choices offered everywhere a date is asked for.
List<(String, DateTime)> expiryPresets(DateTime today) => [
  ('+3 days', addDays(today, 3)),
  ('+1 week', addDays(today, 7)),
  ('+1 month', addMonths(today, 1)),
  ('+6 months', addMonths(today, 6)),
];

/// Calendar for an exact expiry date.
Future<DateTime?> pickExpiryDate(
  BuildContext context, {
  DateTime? initial,
  DateTime? today,
}) {
  final now = today ?? DateTime.now();
  final start = initial ?? addDays(now, 7);
  final first = DateTime(now.year - 1);
  final last = DateTime(now.year + 15);
  return showDatePicker(
    context: context,
    initialDate: start,
    firstDate: start.isBefore(first) ? start : first,
    lastDate: start.isAfter(last) ? start : last,
  );
}
