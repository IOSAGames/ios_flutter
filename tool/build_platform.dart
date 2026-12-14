import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:dart_eval/dart_eval.dart' show Compiler, Program;
import 'package:ios_flutter/src/evc/contract.dart';
import 'package:ios_flutter/src/patch_signature.dart' show platformPublisherKey;

import 'platform_files.dart';
import 'sync_ios_config.dart' show prepareIosConfig, readIosConfig;

enum PlatformTarget {
  app('platform_app', 'platform.evc'),
  hot('platform_hot', 'platform_hot.evc');

  const PlatformTarget(this.directory, this.filename);
  final String directory;
  final String filename;
}

Future<void> main(List<String> arguments) async {
  if (arguments.any((arg) => !const {'--hot', '--remote'}.contains(arg))) {
    stderr.writeln(
      'Usage: dart run tool/build_platform.dart [--hot] [--remote]',
    );
    exitCode = 64;
    return;
  }
  try {
    await buildPlatforms(
      File.fromUri(Platform.script).parent.parent,
      hotOnly: arguments.contains('--hot'),
      sign: arguments.contains('--remote'),
    );
  } catch (error) {
    stderr.writeln('EVC build failed ($error)');
    exitCode = 1;
  }
}

/// Both modules deliberately share the Runner's internal package and entrypoint.
/// Only the source directory and output filename vary.
Future<void> buildPlatforms(
  Directory root, {
  bool syncConfig = false,
  bool hotOnly = false,
  bool sign = false,
}) => withPlatformBuildLock(root, () async {
  final base = root.absolute.uri;
  final config = readIosConfig(root);
  final changes = syncConfig ? prepareIosConfig(root, config) : null;
  final signer = sign || config.patchUri?.scheme == 'http'
      ? await _publisherKeyPair()
      : null;
  final outputs = <File, List<int>>{};
  for (final target in PlatformTarget.values) {
    if (hotOnly && target != PlatformTarget.hot) continue;
    final sources = readPlatformSources(
      Directory.fromUri(base.resolve(target.directory)),
    );
    if (target == PlatformTarget.hot && changes != null) {
      sources['main.dart'] = changes.hotSource.replaceAll('\r\n', '\n');
    }
    final raw = compilePlatform(sources);
    final program = Program.read(Uint8List.fromList(raw).buffer);
    if (!program.typedProgram.exports.any(
      (entry) =>
          entry.library == moduleLibrary && entry.name == moduleEntrypoint,
    )) {
      throw FormatException(
        'Missing $moduleEntrypoint entrypoint in ${target.directory}/main.dart',
      );
    }
    File output(String folder) =>
        File.fromUri(base.resolve('build/$folder/${target.filename}'));
    outputs[output('platform')] = raw;
    if (signer != null) {
      outputs[output('remote_patch')] = await signPlatform(raw, signer);
    }
  }
  writePlatformFiles({...?changes?.files, ...outputs});
  if (changes != null) {
    stdout.writeln('Updated ios/Runner/Info.plist and platform_hot/main.dart');
  }
  for (final file in outputs.keys) {
    stdout.writeln('Generated ${file.path}');
  }
});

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
  final root = (directory ?? Directory(PlatformTarget.hot.directory)).absolute;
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
