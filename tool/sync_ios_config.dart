import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';

import 'build_platform.dart'
    show
        buildPlatformArtifacts,
        rawPlatformPath,
        readPlatformSources,
        signedPlatformPath;
import 'ios_plist.dart';
import 'platform_files.dart';

Future<void> main(List<String> arguments) async {
  if (arguments.isNotEmpty &&
      !(arguments.length == 1 && arguments.single == '--remote')) {
    stderr.writeln('Usage: dart run tool/sync_ios_config.dart [--remote]');
    exitCode = 64;
    return;
  }
  try {
    await syncIosConfig(
      Directory.fromUri(Platform.script.resolve('../')),
      sign: arguments.contains('--remote'),
    );
  } catch (error) {
    stderr.writeln('同步失败：$error');
    exitCode = 1;
  }
}

Future<void> syncIosConfig(
  Directory root, {
  bool sign = false,
}) => withPlatformBuildLock(root, () async {
  final base = root.absolute.uri;
  final configFile = File.fromUri(base.resolve('tool/config.json'));
  final Object? config;
  try {
    config = jsonDecode(configFile.readAsStringSync());
  } on FormatException catch (error) {
    throw FormatException('tool/config.json 格式无效', null, error.offset);
  }
  if (config is! Map<String, dynamic>) {
    throw const FormatException('tool/config.json 需要是 JSON 对象');
  }
  final fields = config;
  String field(String name, {bool optional = false}) {
    final value = fields.containsKey(name)
        ? fields[name]
        : (optional ? '' : null);
    if (value is! String) throw FormatException('$name 需要是字符串');
    return value.trim();
  }

  final appId = field('FACEBOOK_APP_ID', optional: true);
  if (appId.isNotEmpty && !RegExp(r'^[0-9]+$').hasMatch(appId)) {
    throw const FormatException('FACEBOOK_APP_ID 需要是数字 ID');
  }
  final address = fields.containsKey('AppAddress') ? field('AppAddress') : null;
  if (address != null) {
    final uri = _httpUri(address, 'AppAddress');
    if (uri.hasQuery || uri.hasFragment || uri.userInfo.isNotEmpty) {
      throw const FormatException('AppAddress 需要是 API 根地址，只能包含主机、端口和路径');
    }
  }
  final channel = fields.containsKey('AppChannel') ? field('AppChannel') : null;
  if (channel == '') throw const FormatException('AppChannel 不能为空');
  final patchUrl = field('PLATFORM_PATCH_URL');
  final patchUri = patchUrl.isEmpty
      ? null
      : _httpUri(patchUrl, 'PLATFORM_PATCH_URL');

  final plistFile = File.fromUri(base.resolve('ios/Runner/Info.plist'));
  final plist = updateIosPlist(
    plistFile.readAsBytesSync(),
    appId: appId,
    token: field('FACEBOOK_CLIENT_TOKEN', optional: true),
    patchUrl: patchUrl,
    displayName: field('FACEBOOK_DISPLAY_NAME', optional: true),
  );
  final entry = File.fromUri(base.resolve('platform/main.dart'));
  final previous = entry.readAsStringSync();
  final source = updatePlatformSource(
    previous,
    appAddress: address?.replaceFirst(RegExp(r'/+$'), ''),
    appChannel: channel,
  );
  final sources = readPlatformSources(entry.parent);
  sources['main.dart'] = source.replaceAll('\r\n', '\n');
  final (:raw, :signed) = await buildPlatformArtifacts(
    sources,
    sign: sign || patchUri?.scheme == 'http',
  );
  final rawFile = File.fromUri(base.resolve(rawPlatformPath));
  final signedFile = File.fromUri(base.resolve(signedPlatformPath));
  writePlatformFiles({
    plistFile: plist,
    if (source != previous) entry: utf8.encode(source),
    rawFile: raw,
    if (signed != null) signedFile: signed,
  });
  stdout.writeln('已同步 ios/Runner/Info.plist 和 platform/main.dart');
  stdout.writeln('原始 EVC：${rawFile.path}');
  if (signed != null) stdout.writeln('签名 EVC：${signedFile.path}');
});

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
  throw FormatException('$field 需要是有效的 HTTP 或 HTTPS 地址');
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
        throw FormatException('platform/main.dart 中的 $name 需要是顶层字符串常量');
      }
      if (literal.stringValue != value) {
        edits.add((literal: literal, value: value));
      }
    }
  }
  if (values.isNotEmpty) {
    throw FormatException('platform/main.dart 缺少 ${values.keys.join(', ')}');
  }
  for (final edit in edits.reversed) {
    final quoted = jsonEncode(edit.value).replaceAll(r'$', r'\$');
    source = source.replaceRange(edit.literal.offset, edit.literal.end, quoted);
  }
  return source;
}
