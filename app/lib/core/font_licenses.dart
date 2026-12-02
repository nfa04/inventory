// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;

/// Adds the license of the bundled DejaVu Sans font (used for the label PDFs)
/// to Flutter's [LicenseRegistry], so it shows on the open-source licenses page.
void registerFontLicenses() {
  LicenseRegistry.addLicense(() async* {
    final text = await rootBundle.loadString('assets/fonts/DejaVu-LICENSE.txt');
    yield LicenseEntryWithLineBreaks(['DejaVu Sans (font)'], text);
  });
}
