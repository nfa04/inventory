// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:uuid/uuid.dart';

const _uuid = Uuid();

/// Client-generated primary key (UUIDv7: time-ordered, as the contract prefers).
String newId() => _uuid.v7();
