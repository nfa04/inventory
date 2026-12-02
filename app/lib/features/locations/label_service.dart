// SPDX-License-Identifier: AGPL-3.0-or-later
import '../../core/label_codes.dart';
import '../../data/db/database.dart';
import '../../data/repos/location_repo.dart';
import '../../data/repos/repo_support.dart';

/// Returns the label code of [l], generating and assigning one if it has
/// none (retrying on the very unlikely local collision).
Future<String> ensureLocationCode(LocationRepo repo, Location l) async {
  final existing = l.code;
  if (existing != null && existing.isNotEmpty) return existing;
  for (var i = 0; i < 5; i++) {
    final code = generateLocationCode();
    try {
      await repo.assignCode(l.id, code);
      return code;
    } on RepoException catch (e) {
      if (e.code != 'code_in_use') rethrow;
    }
  }
  throw const RepoException('code_in_use', 'Could not generate a unique code');
}
