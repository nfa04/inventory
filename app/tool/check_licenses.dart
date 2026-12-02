// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Checks that every hosted dependency in pubspec.lock is under a license that
// is compatible with AGPL-3.0-or-later (MIT, BSD, Apache-2.0, ISC, Zlib,
// MPL-2.0, public domain). It reads each package's LICENSE file from the pub
// cache and classifies it with text heuristics.
//
// Exit code: 0 = all allowed; 1 = at least one package is disallowed or
// could not be classified (it is printed so a human can review it; add it to
// [reviewed] below, with a justification, once checked).
//
// Usage (from the app/ directory):  dart run tool/check_licenses.dart
//                              or:  dart tool/check_licenses.dart
import 'dart:io';

/// Packages a human has reviewed whose LICENSE text the heuristics cannot
/// classify. Key: package name, value: the SPDX id + why.
const reviewed = <String, String>{
  // 'some_package': 'MIT - verified manually on 2026-12-02',
};

class Pkg {
  Pkg(this.name, this.version, this.source, this.dependency);
  final String name;
  final String version;
  final String source;
  final String dependency;
}

List<Pkg> parseLock(String text) {
  final pkgs = <Pkg>[];
  String? name, version, source, dep;
  void flush() {
    if (name != null) {
      pkgs.add(Pkg(name!, version ?? '', source ?? '', dep ?? ''));
    }
    name = version = source = dep = null;
  }

  var inPackages = false;
  for (final line in text.split('\n')) {
    if (line.startsWith('packages:')) {
      inPackages = true;
      continue;
    }
    if (!inPackages) continue;
    if (line.isNotEmpty && !line.startsWith(' ')) break; // next top-level key
    final m1 = RegExp(r'^  ([A-Za-z0-9_]+):\s*$').firstMatch(line);
    if (m1 != null) {
      flush();
      name = m1.group(1);
      continue;
    }
    final m2 = RegExp(r'^    (version|source|dependency):\s*"?([^"\n]+)"?\s*$')
        .firstMatch(line);
    if (m2 != null) {
      switch (m2.group(1)) {
        case 'version':
          version = m2.group(2);
        case 'source':
          source = m2.group(2);
        case 'dependency':
          dep = m2.group(2);
      }
    }
  }
  flush();
  return pkgs;
}

String pubCacheDir() {
  final env = Platform.environment;
  if (env['PUB_CACHE'] != null) return env['PUB_CACHE']!;
  if (Platform.isWindows) return '${env['LOCALAPPDATA']}\\Pub\\Cache';
  return '${env['HOME']}/.pub-cache';
}

/// Returns the set of SPDX-ish ids found in [licenseText].
Set<String> classify(String licenseText) {
  final t = licenseText.toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  final found = <String>{};
  if (t.contains('permission is hereby granted, free of charge')) {
    found.add('MIT');
  }
  if (t.contains('apache license') && t.contains('version 2.0')) {
    found.add('Apache-2.0');
  }
  if (t.contains('redistribution and use in source and binary forms')) {
    found.add(t.contains('neither the name') ? 'BSD-3-Clause' : 'BSD-2-Clause');
  }
  if (t.contains(
    'permission to use, copy, modify, and/or distribute this '
    'software for any purpose with or without fee',
  )) {
    found.add('ISC');
  }
  if (t.contains(
    'permission to use, copy, modify, and distribute this '
    'software for any purpose with or without fee',
  )) {
    found.add('ISC');
  }
  if (t.contains('altered source versions must be plainly marked') ||
      (t.contains('zlib') && t.contains('provided \'as-is\''))) {
    found.add('Zlib');
  }
  if (t.contains('mozilla public license') && t.contains('2.0')) {
    found.add('MPL-2.0');
  }
  if (t.contains(
        'free and unencumbered software released into the public domain',
      ) ||
      t.contains('cc0 1.0 universal') ||
      t.contains('dedicate any and all copyright interest')) {
    found.add('Unlicense/CC0');
  }
  if (t.contains('the sqlite3 source code is in the public domain') ||
      t.contains('the author disclaims copyright to this source code')) {
    found.add('Public-Domain');
  }
  return found;
}

/// Phrases that mark a license we must not ship.
const disallowedMarkers = <String, String>{
  'gnu affero general public license': 'AGPL text (check manually)',
  'gnu lesser general public license': 'LGPL',
  'gnu general public license': 'GPL',
  'server side public license': 'SSPL',
  'business source license': 'BUSL',
  'noncommercial': 'non-commercial',
  'commons clause': 'Commons Clause',
};

Directory? findPackageDir(Pkg p, String cache) {
  final hosted = Directory('$cache/hosted');
  if (!hosted.existsSync()) return null;
  for (final host in hosted.listSync().whereType<Directory>()) {
    final d = Directory('${host.path}/${p.name}-${p.version}');
    if (d.existsSync()) return d;
  }
  return null;
}

File? findLicenseFile(Directory dir) {
  final names = dir.listSync().whereType<File>().where((f) {
    final n = f.uri.pathSegments.last.toUpperCase();
    return n.startsWith('LICENSE') ||
        n.startsWith('LICENCE') ||
        n.startsWith('COPYING') ||
        n.startsWith('UNLICENSE');
  }).toList();
  return names.isEmpty ? null : names.first;
}

void main(List<String> args) {
  exit(run(args));
}

int run(List<String> args) {
  final lockFile = File(args.isNotEmpty ? args.first : 'pubspec.lock');
  if (!lockFile.existsSync()) {
    stderr.writeln('pubspec.lock not found (run from app/, after pub get)');
    return 2;
  }
  final cache = pubCacheDir();
  final pkgs = parseLock(lockFile.readAsStringSync());
  var bad = 0;
  var checked = 0;
  final summary = <String, int>{};

  for (final p in pkgs) {
    if (p.source == 'sdk') {
      stdout.writeln('  sdk      ${p.name} (Flutter SDK, BSD-3-Clause)');
      continue;
    }
    if (p.source != 'hosted') {
      stdout.writeln(
        '  FAIL     ${p.name}: non-hosted source "${p.source}" needs manual review',
      );
      bad++;
      continue;
    }
    checked++;
    final dir = findPackageDir(p, cache);
    if (dir == null) {
      stdout.writeln(
        '  UNKNOWN  ${p.name} ${p.version}: not in pub cache ($cache); run `flutter pub get`',
      );
      bad++;
      continue;
    }
    final lic = findLicenseFile(dir);
    if (reviewed.containsKey(p.name)) {
      stdout.writeln(
        '  ok       ${p.name} ${p.version}: ${reviewed[p.name]} (manually reviewed)',
      );
      summary.update('reviewed', (v) => v + 1, ifAbsent: () => 1);
      continue;
    }
    if (lic == null) {
      stdout.writeln(
        '  UNKNOWN  ${p.name} ${p.version}: no LICENSE file in ${dir.path}',
      );
      bad++;
      continue;
    }
    final text = lic.readAsStringSync();
    final lower = text.toLowerCase();
    final ids = classify(text);
    // MPL-2.0's text itself names the GPL family (its "Secondary License"
    // definition), so those markers are ignored for MPL-2.0 files.
    final mpl = ids.contains('MPL-2.0');
    final marker = disallowedMarkers.entries
        .where((e) => lower.contains(e.key))
        .where((e) => !(mpl && e.value.contains('GPL')))
        .map((e) => e.value)
        .toList();
    if (marker.isNotEmpty) {
      stdout.writeln(
        '  DENIED   ${p.name} ${p.version}: ${marker.join(', ')} in ${lic.path}',
      );
      bad++;
    } else if (ids.isEmpty) {
      stdout.writeln(
        '  UNKNOWN  ${p.name} ${p.version}: cannot classify ${lic.path}',
      );
      bad++;
    } else {
      stdout.writeln(
        '  ok       ${p.name} ${p.version}: ${ids.join(' + ')} (${p.dependency})',
      );
      for (final id in ids) {
        summary.update(id, (v) => v + 1, ifAbsent: () => 1);
      }
    }
  }

  stdout.writeln('');
  stdout.writeln(
    'Checked $checked hosted packages: '
    '${summary.entries.map((e) => '${e.key}=${e.value}').join(', ')}',
  );
  if (bad > 0) {
    stdout.writeln(
      'FAILED: $bad package(s) disallowed or unclassifiable (see above).',
    );
    return 1;
  }
  stdout.writeln('OK: all licenses allowed.');
  return 0;
}
