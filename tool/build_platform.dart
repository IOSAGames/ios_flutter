import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:dart_eval/dart_eval.dart';
import 'package:dart_eval/dart_eval_bridge.dart';

import 'package:ios_flutter/src/evc/contract.dart';
import 'package:ios_flutter/src/patch_signature.dart' show platformPublisherKey;

Future<void> main(List<String> arguments) async {
  final remote = arguments.length == 1 && arguments.single == '--remote';
  if (arguments.isNotEmpty && !remote) {
    stderr.writeln('Usage: dart run tool/build_platform.dart [--remote]');
    exitCode = 64;
    return;
  }
  final bytes = compilePlatform(readPlatformSources());
  final signed = remote
      ? await signPlatform(bytes, await _publisherKeyPair())
      : null;
  final asset = File('assets/platform.evc');
  asset.parent.createSync(recursive: true);
  asset.writeAsBytesSync(bytes);
  stdout.writeln('Generated ${asset.path}');
  if (signed != null) {
    final distribution = File('build/remote_patch/platform.evc');
    distribution.parent.createSync(recursive: true);
    distribution.writeAsBytesSync(signed);
    stdout.writeln('Signed ${distribution.path}');
  }
}

Future<SimpleKeyPair> _publisherKeyPair() async {
  final env = Platform.environment;
  final keyPath =
      env['PLATFORM_EVC_SIGNING_KEY'] ??
      (Platform.isWindows
          ? '${env['LOCALAPPDATA']}/ios_flutter/evc-signing/ed25519.seed'
          : '${env['HOME']}/.config/ios_flutter/evc-signing/ed25519.seed');
  final seed = await File(keyPath).readAsBytes();
  if (seed.length != 32) {
    throw const FormatException('Expected a 32-byte Ed25519 signing seed');
  }
  final pair = await Ed25519().newKeyPairFromSeed(seed);
  final publicKey = await pair.extractPublicKey();
  if (base64Encode(publicKey.bytes) != platformPublisherKey) {
    throw StateError(
      'Signing key does not match the publisher key embedded in Runner',
    );
  }
  return pair;
}

Future<List<int>> signPlatform(List<int> bytes, SimpleKeyPair keyPair) async {
  final signature = await Ed25519().sign(bytes, keyPair: keyPair);
  return [...bytes, ...signature.bytes];
}

Map<String, String> readPlatformSources([Directory? directory]) {
  final root = (directory ?? Directory('platform')).absolute;
  final files = root
      .listSync(recursive: true, followLinks: false)
      .whereType<File>();
  return {
    for (final file in files)
      if (file.path.endsWith('.dart'))
        file.uri.path.substring(root.uri.path.length): file.readAsStringSync(),
  };
}

List<int> compilePlatform(Map<String, String> sources) {
  final compiler = Compiler();
  const string = BridgeTypeAnnotation(BridgeTypeRef(CoreTypes.string));
  const object = BridgeTypeAnnotation(BridgeTypeRef(CoreTypes.object));
  const nothing = BridgeTypeAnnotation(BridgeTypeRef(CoreTypes.voidType));
  const params = BridgeTypeAnnotation(
    BridgeTypeRef(CoreTypes.map, [string, object]),
  );
  const strings = BridgeTypeAnnotation(
    BridgeTypeRef(CoreTypes.map, [string, string]),
  );
  const done = BridgeTypeAnnotation(BridgeTypeRef(CoreTypes.future, [nothing]));
  const response = BridgeTypeAnnotation(
    BridgeTypeRef(CoreTypes.future, [params]),
  );
  const info = BridgeTypeAnnotation(BridgeTypeRef(CoreTypes.future, [strings]));
  const value = BridgeParameter('value', string, false);
  const pair = [BridgeParameter('key', string, false), value];
  const methods = {
    'registerPostMessage': BridgeFunctionDef(
      returns: nothing,
      params: [
        BridgeParameter(
          'callback',
          BridgeTypeAnnotation(BridgeTypeRef(CoreTypes.function)),
          false,
        ),
      ],
    ),
    'tryDecodeJson': BridgeFunctionDef(
      returns: BridgeTypeAnnotation(BridgeTypeRef(CoreTypes.dynamic)),
      params: [value],
    ),
    'randomBytes16': BridgeFunctionDef(
      returns: BridgeTypeAnnotation(
        BridgeTypeRef(CoreTypes.list, [
          BridgeTypeAnnotation(BridgeTypeRef(CoreTypes.int)),
        ]),
      ),
    ),
    'readDeviceInfo': BridgeFunctionDef(returns: info),
    'startupValues': BridgeFunctionDef(returns: strings),
    'saveWebAddress': BridgeFunctionDef(returns: done, params: [value]),
    'sendHttpsPost': BridgeFunctionDef(
      returns: response,
      params: [
        BridgeParameter('url', string, false),
        BridgeParameter('contentType', string, false),
        BridgeParameter('body', string, false),
      ],
    ),
    'prepareFacebook': BridgeFunctionDef(returns: done, params: pair),
    'presentWebPage': BridgeFunctionDef(
      returns: done,
      params: [
        BridgeParameter('url', string, false),
        BridgeParameter('settings', params, false),
        BridgeParameter('script', string, false),
      ],
    ),
  };
  for (final method in methods.entries) {
    compiler.defineBridgeTopLevelFunction(
      BridgeFunctionDeclaration(bridgeLibrary, method.key, method.value),
    );
  }
  // dart_eval 0.8.3 resolves part and part-of directives by absolute URI.
  final directive = RegExp(r"^(part(?: of)? )'([^':]+)';", multiLine: true);
  final units = <String, String>{};
  for (final entry in sources.entries) {
    final uri = Uri.parse('package:$modulePackage/${entry.key}');
    units[entry.key] = entry.value.replaceAllMapped(
      directive,
      (m) => "${m[1]}'${uri.resolve(m[2]!)}';",
    );
  }
  return compiler.compile({modulePackage: units}).write();
}
