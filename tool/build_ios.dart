import 'dart:io';

import 'build_platform.dart' show buildPlatforms;

Future<void> main(List<String> arguments) async {
  // Keep accepting --prepare-only for existing scripts. Preparation is now the default.
  if (arguments.any(
    (arg) => !const {'--prepare-only', '--remote'}.contains(arg),
  )) {
    stderr.writeln('Usage: dart run tool/build_ios.dart [--remote]');
    exitCode = 64;
    return;
  }
  final root = File.fromUri(Platform.script).parent.parent;
  try {
    await buildPlatforms(
      root,
      syncConfig: true,
      sign: arguments.contains('--remote'),
    );
    stdout.writeln(
      'iOS configuration and both EVC files are ready. You can now build the app in Xcode.',
    );
  } catch (error) {
    stderr.writeln('iOS build preparation failed ($error)');
    exitCode = 1;
  }
}
