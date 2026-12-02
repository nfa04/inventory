// SPDX-License-Identifier: AGPL-3.0-or-later

/// RFC 3339 UTC with milliseconds, e.g. `2026-12-02T10:15:30.123Z`.
String fmtTs(DateTime t) {
  final u = DateTime.fromMillisecondsSinceEpoch(
    t.millisecondsSinceEpoch,
    isUtc: true,
  );
  return u.toIso8601String();
}

DateTime parseTs(String s) {
  final t = DateTime.parse(s).toUtc();
  return DateTime.fromMillisecondsSinceEpoch(
    t.millisecondsSinceEpoch,
    isUtc: true,
  );
}

DateTime? parseTsOrNull(Object? s) => s == null ? null : parseTs(s as String);

/// `YYYY-MM-DD`.
String fmtDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
