// SPDX-License-Identifier: AGPL-3.0-or-later
import '../../core/api_client.dart';
import '../../data/repos/repo_support.dart';

/// Human-friendly text for errors the UI can run into.
String friendlyError(Object e) {
  if (e is RepoException) {
    return switch (e.code) {
      'has_children' =>
        'This location still has sub-locations. Move or delete them first.',
      'has_items' =>
        'This location still contains items. Move or remove them first.',
      'code_in_use' => e.message,
      'cycle' => 'A location cannot be moved into itself or its sub-locations.',
      'not_found' => 'That no longer exists (it may have been deleted).',
      'validation' => e.message,
      _ => e.message,
    };
  }
  if (e is ApiException) return friendlyApiError(e);
  return 'Something went wrong: $e';
}

String friendlyApiError(ApiException e) {
  return switch (e.code) {
    'network' =>
      "Can't reach the server. Check the address and your connection.",
    'unauthorized' => 'Wrong username or password.',
    'forbidden' => "You don't have permission to do that.",
    'not_found' => 'The server could not find that (check the server address).',
    'validation' => e.message.isEmpty ? 'That input was rejected.' : e.message,
    'conflict' => e.message.isEmpty ? 'That already exists.' : e.message,
    _ => 'Server error: ${e.message}',
  };
}
