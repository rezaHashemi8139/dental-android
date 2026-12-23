// Builds the phone's Persian locale from the desktop's fa.json, the single source of Persian text.
//
//   dart run tool/l10n/sync_locale.dart --desktop <path to dental-desktop/src/locales/fa.json>
//   flutter gen-l10n
//
// Writes lib/l10n/app_fa.arb, lib/l10n/message_lookup.g.dart and the Android app name. Fails (exit 1) on a key
// missing from both sources, a phone text that differs from the desktop's, a name collision or i18next syntax the phone cannot use.
import 'dart:convert';
import 'dart:io';

const desktopKeysFile = 'tool/l10n/desktop_keys.txt';
const phoneKeysFile = 'tool/l10n/phone_keys.fa.json';
const arbFile = 'lib/l10n/app_fa.arb';
const lookupFile = 'lib/l10n/message_lookup.g.dart';
const androidStringsFile = 'android/app/src/main/res/values/strings.xml';
const appNameKey = 'assistant.title';
const testAppNameKey = 'mobile.testBuild.appName';
const groupSuffix = '.*';
const commentKey = '_comment';

final placeholderPattern = RegExp(r'\{\{\s*(\w+)\s*\}\}');
final unsupportedSyntax = RegExp(r'\$t\(|_(zero|one|two|few|many|other)$');

void main(List<String> args) {
  final desktopIndex = args.indexOf('--desktop');
  if (desktopIndex < 0 || desktopIndex + 1 >= args.length) {
    stderr.writeln('Usage: dart run tool/l10n/sync_locale.dart --desktop <dental-desktop/src/locales/fa.json>');
    exit(2);
  }
  final errors = <String>[];
  final desktop = flatten(readJson(args[desktopIndex + 1]));
  final phone = flatten(readJson(phoneKeysFile))..removeWhere((key, _) => key.startsWith(commentKey));

  final selected = <String, String>{};
  for (final entry in readKeyList()) {
    if (entry.endsWith(groupSuffix)) {
      final prefix = entry.substring(0, entry.length - 1);
      final group = desktop.keys.where((key) => key.startsWith(prefix)).toList();
      if (group.isEmpty) errors.add('Desktop group missing: $entry');
      for (final key in group) {
        selected[key] = desktop[key]!;
      }
    } else if (desktop.containsKey(entry)) {
      selected[entry] = desktop[entry]!;
    } else {
      errors.add('Desktop key missing: $entry');
    }
  }
  phone.forEach((key, text) {
    final desktopText = desktop[key];
    if (desktopText == null) {
      selected[key] = text;
      return;
    }
    // Two versions of one text: an old sentence could come back with the next change of either file.
    if (desktopText != text) {
      errors.add('The phone copy of $key differs from the desktop text: take it out of $phoneKeysFile');
    }
    selected[key] = desktopText;
  });

  final names = <String, String>{};
  for (final key in selected.keys) {
    if (unsupportedSyntax.hasMatch(key) || unsupportedSyntax.hasMatch(selected[key]!)) {
      errors.add('i18next syntax the phone cannot use: $key');
    }
    final name = dartName(key);
    final other = names[name];
    if (other != null) errors.add('Name collision: $key and $other both become $name');
    names[name] = key;
  }
  for (final key in [appNameKey, testAppNameKey]) {
    if (!selected.containsKey(key)) errors.add('App name key missing: $key');
  }

  if (errors.isNotEmpty) {
    errors.forEach(stderr.writeln);
    exit(1);
  }
  final keys = selected.keys.toList()..sort();
  File(arbFile).writeAsStringSync(buildArb(keys, selected));
  File(lookupFile).writeAsStringSync(buildLookup(keys, selected));
  File(androidStringsFile).writeAsStringSync(buildAndroidStrings(selected));
  stdout.writeln('Wrote ${keys.length} keys to $arbFile, $lookupFile and $androidStringsFile.');
}

Object? readJson(String path) {
  final file = File(path);
  if (!file.existsSync()) {
    stderr.writeln('File not found: $path');
    exit(1);
  }
  return jsonDecode(file.readAsStringSync());
}

List<String> readKeyList() =>
    File(desktopKeysFile)
        .readAsLinesSync()
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty && !line.startsWith('#'))
        .toList();

Map<String, String> flatten(Object? node, [String prefix = '']) {
  final result = <String, String>{};
  if (node is Map<String, dynamic>) {
    node.forEach((key, value) => result.addAll(flatten(value, prefix.isEmpty ? key : '$prefix.$key')));
  } else if (node is String) {
    result[prefix] = node;
  }
  return result;
}

List<String> placeholders(String text) =>
    placeholderPattern.allMatches(text).map((m) => m.group(1)!).toSet().toList()..sort();

/// `assistant.reasons.ai_disabled` -> `assistantReasonsAiDisabled`.
String dartName(String key) {
  final parts = key.split(RegExp(r'[._]')).where((part) => part.isNotEmpty).toList();
  return parts.first + parts.skip(1).map((part) => part[0].toUpperCase() + part.substring(1)).join();
}

String buildArb(List<String> keys, Map<String, String> texts) {
  final arb = <String, Object>{'@@locale': 'fa'};
  for (final key in keys) {
    final text = texts[key]!;
    final name = dartName(key);
    arb[name] = text.replaceAllMapped(placeholderPattern, (m) => '{${m.group(1)}}');
    final meta = <String, Object>{'description': key};
    final names = placeholders(text);
    if (names.isNotEmpty) {
      meta['placeholders'] = {
        for (final p in names) p: {'type': 'String'},
      };
    }
    arb['@$name'] = meta;
  }
  return '${const JsonEncoder.withIndent('  ').convert(arb)}\n';
}

String buildLookup(List<String> keys, Map<String, String> texts) {
  final out = StringBuffer()
    ..writeln('// Generated by tool/l10n/sync_locale.dart. Do not edit.')
    ..writeln('// dart format off')
    ..writeln('// Looks up a message by its desktop key, for keys that arrive at run time from the bridge.')
    ..writeln("import 'generated/app_localizations.dart';")
    ..writeln()
    ..writeln('String? lookupMessage(AppLocalizations l, String key, [Map<String, String> values = const {}]) {')
    ..writeln('  return switch (key) {');
  for (final key in keys) {
    final names = placeholders(texts[key]!);
    final call = names.isEmpty
        ? 'l.${dartName(key)}'
        : 'l.${dartName(key)}(${names.map((p) => "$p: values['$p'] ?? ''").join(', ')})';
    out.writeln("    '$key' => $call,");
  }
  out
    ..writeln('    _ => null,')
    ..writeln('  };')
    ..writeln('}');
  return out.toString();
}

String buildAndroidStrings(Map<String, String> texts) =>
    '<?xml version="1.0" encoding="utf-8"?>\n'
    '<!-- Generated by tool/l10n/sync_locale.dart from $appNameKey and $testAppNameKey. Do not edit. -->\n'
    '<resources>\n'
    '    <string name="app_name">${escapeXml(texts[appNameKey]!)}</string>\n'
    '    <string name="app_name_test">${escapeXml(texts[testAppNameKey]!)}</string>\n'
    '</resources>\n';

String escapeXml(String text) => text.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll("'", r"\'");
