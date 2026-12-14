import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';

import 'ios_plist.dart';
import 'platform_files.dart';

Future<void> main(List<String> arguments) async {
  if (arguments.isNotEmpty) {
    stderr.writeln('Usage: dart run tool/sync_ios_config.dart');
    exitCode = 64;
    return;
  }
  try {
    await syncIosConfig(File.fromUri(Platform.script).parent.parent);
  } catch (error) {
    stderr.writeln('Configuration sync failed ($error)');
    exitCode = 1;
  }
}

Future<void> syncIosConfig(Directory root) =>
    withPlatformBuildLock(root, () async {
      final changes = prepareIosConfig(root, readIosConfig(root));
      writePlatformFiles(changes.files);
      stdout.writeln(
        'Updated ios/Runner/Info.plist and platform_hot/main.dart. Skipped EVC compilation.',
      );
    });

typedef IosConfig = ({
  String appId,
  String token,
  String displayName,
  String? address,
  String? channel,
  Uri? patchUri,
});

IosConfig readIosConfig(Directory root) {
  final base = root.absolute.uri;
  final configFile = File.fromUri(base.resolve('tool/config.json'));
  final Object? config;
  try {
    config = jsonDecode(configFile.readAsStringSync());
  } on FormatException catch (error) {
    throw FormatException(
      'Invalid JSON in tool/config.json',
      null,
      error.offset,
    );
  }
  if (config is! Map<String, dynamic>) {
    throw const FormatException('tool/config.json must contain a JSON object');
  }
  final fields = config;
  String field(String name, {bool optional = false}) {
    final value = fields.containsKey(name)
        ? fields[name]
        : (optional ? '' : null);
    if (value is! String) throw FormatException('$name must be a string');
    return value.trim();
  }

  final appId = field('FACEBOOK_APP_ID', optional: true);
  if (appId.isNotEmpty && !RegExp(r'^[0-9]+$').hasMatch(appId)) {
    throw const FormatException('FACEBOOK_APP_ID must contain only digits');
  }
  final address = fields.containsKey('AppAddress') ? field('AppAddress') : null;
  if (address != null) {
    final uri = _httpUri(address, 'AppAddress');
    if (uri.hasQuery || uri.hasFragment || uri.userInfo.isNotEmpty) {
      throw const FormatException(
        'AppAddress must be an API base URL with only a scheme, host, optional port and path',
      );
    }
  }
  final channel = fields.containsKey('AppChannel') ? field('AppChannel') : null;
  if (channel == '') throw const FormatException('AppChannel cannot be empty');
  final patchUrl = field('PLATFORM_PATCH_URL');
  final patchUri = patchUrl.isEmpty
      ? null
      : _httpUri(patchUrl, 'PLATFORM_PATCH_URL');

  return (
    appId: appId,
    token: field('FACEBOOK_CLIENT_TOKEN', optional: true),
    displayName: field('FACEBOOK_DISPLAY_NAME', optional: true),
    address: address?.replaceFirst(RegExp(r'/+$'), ''),
    channel: channel,
    patchUri: patchUri,
  );
}

/// Stage source and plist together. A full build compiles the staged source
/// before committing anything, so compilation/signing failures leave both alone.
({String hotSource, Map<File, List<int>> files}) prepareIosConfig(
  Directory root,
  IosConfig config,
) {
  final base = root.absolute.uri;
  final plistFile = File.fromUri(base.resolve('ios/Runner/Info.plist'));
  final plist = updateIosPlist(
    plistFile.readAsBytesSync(),
    appId: config.appId,
    token: config.token,
    patchUrl: config.patchUri?.toString() ?? '',
    displayName: config.displayName,
  );
  final entry = File.fromUri(base.resolve('platform_hot/main.dart'));
  final previous = entry.readAsStringSync();
  final source = updatePlatformSource(
    previous,
    appAddress: config.address,
    appChannel: config.channel,
  );
  return (
    hotSource: source,
    files: {
      plistFile: plist,
      if (source != previous) entry: utf8.encode(source),
    },
  );
}

Uri _httpUri(String value, String field) {
  try {
    final uri = Uri.parse(value);
    if ((uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty &&
        !RegExp(r'[\s\\]').hasMatch(value) &&
        uri.port > 0 &&
        uri.port <= 65535) {
      return uri;
    }
  } on FormatException {
    // Report the field name without exposing credentials or query parameters.
  }
  throw FormatException('$field must be a valid HTTP or HTTPS URL');
}

/// Edits only the two top-level string initializers, preserving surrounding source.
String updatePlatformSource(
  String source, {
  String? appAddress,
  String? appChannel,
}) {
  final values = {
    if (appAddress != null) '_appAddress': appAddress,
    if (appChannel != null) '_appChannel': appChannel,
  };
  if (values.isEmpty) return source;
  final unit = parseString(content: source, path: 'main.dart').unit;
  final edits = <({Expression literal, String value})>[];
  for (final declaration
      in unit.declarations.whereType<TopLevelVariableDeclaration>()) {
    for (final variable in declaration.variables.variables) {
      final name = variable.name.lexeme;
      final value = values.remove(name);
      if (value == null) continue;
      final literal = variable.initializer;
      if (!declaration.variables.isConst || literal is! StringLiteral) {
        throw FormatException(
          '$name must be a top-level string constant in platform_hot/main.dart',
        );
      }
      if (literal.stringValue != value) {
        edits.add((literal: literal, value: value));
      }
    }
  }
  if (values.isNotEmpty) {
    throw FormatException(
      'Missing ${values.keys.join(', ')} in platform_hot/main.dart',
    );
  }
  for (final edit in edits.reversed) {
    final quoted = jsonEncode(edit.value).replaceAll(r'$', r'\$');
    source = source.replaceRange(edit.literal.offset, edit.literal.end, quoted);
  }
  return source;
}
