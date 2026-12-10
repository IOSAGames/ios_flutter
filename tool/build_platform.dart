import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';

import 'package:ios_flutter/src/quickjs/bundle.dart';
import 'package:ios_flutter/src/patch_signature.dart' show platformPublisherKey;

Future<void> main(List<String> arguments) async {
  final remote = arguments.length == 1 && arguments.single == '--remote';
  if (arguments.isNotEmpty && !remote) {
    stderr.writeln('Usage: dart run tool/build_platform.dart [--remote]');
    exitCode = 64;
    return;
  }
  final bytes = bundlePlatform(readPlatformSources());
  final signed = remote
      ? await signPlatform(bytes, await _publisherKeyPair())
      : null;
  final asset = File('assets/platform.qjs');
  asset.parent.createSync(recursive: true);
  asset.writeAsBytesSync(bytes);
  stdout.writeln('Generated ${asset.path}');
  if (signed != null) {
    final distribution = File('build/remote_patch/platform.qjs');
    distribution.parent.createSync(recursive: true);
    distribution.writeAsBytesSync(signed);
    stdout.writeln('Signed ${distribution.path}');
  }
}

Future<SimpleKeyPair> _publisherKeyPair() async {
  final env = Platform.environment;
  final keyPath =
      env['PLATFORM_PATCH_SIGNING_KEY'] ??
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
      if (file.path.endsWith('.js'))
        Uri.decodeComponent(file.uri.path.substring(root.uri.path.length)): file
            .readAsStringSync()
            .replaceAll('\r\n', '\n'),
  };
}

List<int> bundlePlatform(Map<String, String> sources) {
  if (!sources.containsKey('main.js')) {
    throw const FormatException('Missing main.js');
  }
  final names = sources.keys.toList()..sort();
  return utf8.encode(
    jsonEncode({
      'format': platformBundleFormat,
      'modules': {for (final name in names) name: sources[name]},
    }),
  );
}
