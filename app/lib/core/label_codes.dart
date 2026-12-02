// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:math';

/// Prefix of generated location label codes.
const locationCodePrefix = 'INVLOC:';

/// Crockford base32 alphabet (no I, L, O, U).
const crockfordAlphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';

final _secure = Random.secure();

/// `INVLOC:` + 6 Crockford base32 chars, e.g. `INVLOC:7K3QX9`.
String generateLocationCode([Random? random]) {
  final r = random ?? _secure;
  final buf = StringBuffer(locationCodePrefix);
  for (var i = 0; i < 6; i++) {
    buf.write(crockfordAlphabet[r.nextInt(32)]);
  }
  return buf.toString();
}

final _generatedRe = RegExp(r'^INVLOC:[0-9A-HJKMNP-TV-Z]{6}$');

/// True if [code] has the generated-label format. Any other scanned string is
/// still a valid (foreign sticker) code.
bool isGeneratedLocationCode(String code) => _generatedRe.hasMatch(code);
