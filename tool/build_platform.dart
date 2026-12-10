import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:dart_eval/dart_eval.dart' show Compiler;
import 'package:ios_flutter/src/evc/contract.dart';
import 'package:ios_flutter/src/patch_signature.dart' show platformPublisherKey;

import 'platform_files.dart';

const rawPlatformPath = 'build/platform/platform.evc';
const signedPlatformPath = 'build/remote_patch/platform.evc';

Future<void> main(List<String> arguments) async {
  final remote = arguments.length == 1 && arguments.single == '--remote';
  if (arguments.isNotEmpty && !remote) {
    stderr.writeln('Usage: dart run tool/build_platform.dart [--remote]');
    exitCode = 64;
    return;
  }
  await withPlatformBuildLock(Directory.current, () async {
    final (:raw, :signed) = await buildPlatformArtifacts(
      readPlatformSources(),
      sign: remote,
    );
    final asset = File(rawPlatformPath);
    final distribution = File(signedPlatformPath);
    writePlatformFiles({asset: raw, if (signed != null) distribution: signed});
    stdout.writeln('Generated ${asset.path}');
    if (signed != null) stdout.writeln('Signed ${distribution.path}');
  });
}

Future<({List<int> raw, List<int>? signed})> buildPlatformArtifacts(
  Map<String, String> sources, {
  required bool sign,
}) async {
  final raw = compilePlatform(sources);
  final signed = sign
      ? await signPlatform(raw, await _publisherKeyPair())
      : null;
  return (raw: raw, signed: signed);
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
      if (file.path.endsWith('.dart'))
        Uri.decodeComponent(file.uri.path.substring(root.uri.path.length)): file
            .readAsStringSync()
            .replaceAll('\r\n', '\n'),
  };
}

List<int> compilePlatform(Map<String, String> sources) {
  if (!sources.containsKey('main.dart')) {
    throw const FormatException('Missing main.dart');
  }
  return Compiler().compile({modulePackage: sources}).write();
}
