import 'dart:io';

import 'package:test/test.dart';

/// Clean Architecture Fitness Test:
/// Verifies at CI time that NO pure domain package imports Flutter, SQLite, HTTP,
/// Bloc, GetIt, or LLM driver packages, and NO presentation feature imports *_data directly.
void main() {
  test('Pure *_domain packages have zero forbidden framework/infrastructure imports', () {
    final packagesDir = _resolvePackagesDir();
    final forbiddenPatterns = <String>[
      'package:flutter/',
      'package:sqflite/',
      'package:drift/',
      'package:sqlite3/',
      'package:http/',
      'package:dio/',
      'package:bloc/',
      'package:flutter_bloc/',
      'package:get_it/',
      'package:flutter_gemma/',
      'package:llamadart/',
      'package:corpus_data/',
      'package:guidance_data/',
    ];

    final violations = <String>[];

    for (final entity in packagesDir.listSync().whereType<Directory>()) {
      final pkgName = entity.path.split(Platform.pathSeparator).last;
      if (!pkgName.endsWith('_domain')) continue;

      final libDir = Directory('${entity.path}${Platform.pathSeparator}lib');
      if (!libDir.existsSync()) continue;

      for (final file in libDir.listSync(recursive: true).whereType<File>()) {
        if (!file.path.endsWith('.dart')) continue;
        final content = file.readAsStringSync();
        for (final forbidden in forbiddenPatterns) {
          if (content.contains(forbidden)) {
            violations.add('${file.path} imports forbidden $forbidden');
          }
        }
      }
    }

    expect(violations, isEmpty, reason: violations.join('\n'));
  });

  test('Presentation feature_* packages never directly import *_data adapters', () {
    final packagesDir = _resolvePackagesDir();
    final violations = <String>[];

    for (final entity in packagesDir.listSync().whereType<Directory>()) {
      final pkgName = entity.path.split(Platform.pathSeparator).last;
      if (!pkgName.startsWith('feature_')) continue;

      final libDir = Directory('${entity.path}${Platform.pathSeparator}lib');
      if (!libDir.existsSync()) continue;

      for (final file in libDir.listSync(recursive: true).whereType<File>()) {
        if (!file.path.endsWith('.dart')) continue;
        final content = file.readAsStringSync();
        if (RegExp(r"import\s+'package:[a-z0-9_]+_data/").hasMatch(content)) {
          violations.add('${file.path} directly imports a *_data package');
        }
      }
    }

    expect(violations, isEmpty, reason: violations.join('\n'));
  });
}

Directory _resolvePackagesDir() {
  var current = Directory.current;
  for (var i = 0; i < 4; i++) {
    final candidate = Directory('${current.path}${Platform.pathSeparator}packages');
    if (candidate.existsSync()) return candidate;
    current = current.parent;
  }
  throw StateError('Could not locate workspace packages/ directory from ${Directory.current.path}');
}
