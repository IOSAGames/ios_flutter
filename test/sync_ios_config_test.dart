import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dart_eval/dart_eval.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ios_flutter/src/evc/contract.dart';
import 'package:propertylistserialization/propertylistserialization.dart';

import '../tool/build_platform.dart' show buildPlatforms;
import '../tool/sync_ios_config.dart';

void main() {
  late Directory root;
  late File config,
      source,
      appSource,
      plist,
      bytecode,
      signed,
      appBytecode,
      appSigned;
  const address = r"https://settings.example/a'b/$v2";
  const channel = r'''Store🌍'"\${channel}''';
  const patch = 'https://patches.example/platform.evc';
  const settings = {
    'AppAddress': address,
    'AppChannel': channel,
    'FACEBOOK_APP_ID': '2222',
    'FACEBOOK_CLIENT_TOKEN': 'new-token',
    'FACEBOOK_DISPLAY_NAME': 'App & Browser',
    'PLATFORM_PATCH_URL': patch,
  };
  final previous = {
    'CFBundleName': 'Runner',
    'FacebookAppID': '1111',
    'FacebookClientToken': 'previous-token',
    'PlatformPatchURL': 'https://old.example/patch',
    'PlatformPatchSHA256': 'obsolete',
    'CFBundleURLTypes': [
      {
        'CFBundleURLName': 'Keep this group',
        'CFBundleURLSchemes': ['custom', 'fb1111', 'fb2222'],
      },
      {
        'CFBundleURLSchemes': ['fb1111'],
      },
      {
        'CFBundleURLSchemes': ['another'],
      },
    ],
    'Unmanaged': {
      'Enabled': true,
      'Choices': ['A', 'B'],
    },
  };

  Map readPlist({bool binary = false}) {
    if (binary) {
      return PropertyListSerialization.propertyListWithData(
        ByteData.sublistView(plist.readAsBytesSync()),
      ) as Map;
    }
    return PropertyListSerialization.propertyListWithString(
      plist.readAsStringSync(),
    ) as Map;
  }

  void assertBytecodeConfig(String api, String channelName) {
    final runtime = Runtime(bytecode.readAsBytesSync().buffer);
    expect(runtime.executeLib(moduleLibrary, 'configuredAddress'), api);
    expect(runtime.executeLib(moduleLibrary, 'configuredChannel'), channelName);
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('ios-config-test-');
    addTearDown(() => root.deleteSync(recursive: true));
    File file(String path) {
      final result = File.fromUri(root.uri.resolve(path));
      result.parent.createSync(recursive: true);
      return result;
    }

    config = file('tool/config.json')..writeAsStringSync(jsonEncode(settings));
    appSource = file('platform_app/main.dart')
      ..writeAsStringSync(
        'Future<void> initialization(Map host, Map<String, String> configuration) async {}',
      );
    source = file('platform_hot/main.dart')
      ..writeAsStringSync("""
const _appAddress = 'https://old.example/api';
const _appChannel = 'old-channel';
String configuredAddress() => _appAddress;
String configuredChannel() => _appChannel;
Future<void> initialization(Map host, Map<String, String> configuration) async {}
""");
    plist = file('ios/Runner/Info.plist');
    appBytecode = file('build/platform/platform.evc');
    appSigned = file('build/remote_patch/platform.evc');
    bytecode = file('build/platform/platform_hot.evc');
    signed = file('build/remote_patch/platform_hot.evc');
  });

  test(
    'config-only sync updates hot code and plist, leaving every EVC alone',
    () async {
      final originalApp = appSource.readAsBytesSync();
      plist.writeAsStringSync(
        PropertyListSerialization.stringWithPropertyList(previous),
      );
      // Even an HTTP URL must not require a signing key during sync.
      config.writeAsStringSync(
        jsonEncode({
          ...settings,
          'PLATFORM_PATCH_URL': 'http://example.test/platform.evc',
        }),
      );
      final originalConfig = config.readAsBytesSync();
      bytecode.writeAsBytesSync([1, 2, 3]);
      appSigned.writeAsBytesSync([4, 5, 6]);
      await syncIosConfig(root);
      expect(
        source.readAsStringSync(),
        contains(
          updatePlatformSource(
            "const _appAddress = 'old';",
            appAddress: address,
          ),
        ),
      );
      expect(source.readAsStringSync(), isNot(contains('old-channel')));
      expect(appSource.readAsBytesSync(), originalApp);
      expect(
        readPlist()['PlatformPatchURL'],
        'http://example.test/platform.evc',
      );
      expect(readPlist()['FacebookAppID'], '2222');
      expect(bytecode.readAsBytesSync(), [1, 2, 3]);
      expect(appSigned.readAsBytesSync(), [4, 5, 6]);
      expect(appBytecode.existsSync(), isFalse);
      expect(signed.existsSync(), isFalse);
      expect(config.readAsBytesSync(), originalConfig);
    },
  );

  test('hot-only build compiles current hot sources without touching config or app', () async {
    final originalSource = source.readAsBytesSync();
    final originalConfig = config.readAsBytesSync();
    appBytecode.writeAsBytesSync([10, 20, 30]);
    appSigned.writeAsBytesSync([40, 50]);
    appSource.writeAsStringSync('this is invalid');
    await buildPlatforms(root, hotOnly: true);
    assertBytecodeConfig('https://old.example/api', 'old-channel');
    expect(source.readAsBytesSync(), originalSource);
    expect(config.readAsBytesSync(), originalConfig);
    expect(plist.existsSync(), isFalse);
    expect(appBytecode.readAsBytesSync(), [10, 20, 30]);
    expect(appSigned.readAsBytesSync(), [40, 50]);
  });

  for (final binary in [false, true]) {
    test(
      'sync updates module and ${binary ? 'binary' : 'XML'} plist idempotently',
      () async {
        if (binary) {
          plist.writeAsBytesSync(
            Uint8List.sublistView(
              PropertyListSerialization.dataWithPropertyList(previous),
            ),
          );
        } else {
          plist.writeAsStringSync(
            PropertyListSerialization.stringWithPropertyList(previous),
          );
        }
        await buildPlatforms(root, syncConfig: true);
        assertBytecodeConfig(address, channel);
        expect(appBytecode.existsSync(), isTrue);
        expect(appSigned.existsSync(), isFalse);
        expect(
          appBytecode.readAsBytesSync(),
          isNot(bytecode.readAsBytesSync()),
        );
        final empty = Program.read(appBytecode.readAsBytesSync().buffer);
        expect(
          empty.typedProgram.exports.any(
            (e) => e.library == moduleLibrary && e.name == moduleEntrypoint,
          ),
          isTrue,
        );
        final updatedSource = source.readAsStringSync();
        expect(updatedSource, isNot(contains('old.example')));
        expect(updatedSource, isNot(contains('old-channel')));
        expect(signed.existsSync(), isFalse);
        final updated = readPlist(binary: binary);
        expect(updated['PlatformPatchURL'], patch);
        expect(updated.containsKey('PlatformPatchSHA256'), isFalse);
        expect(updated['FacebookAppID'], '2222');
        expect(updated['FacebookClientToken'], 'new-token');
        expect(updated['FacebookDisplayName'], 'App & Browser');
        expect(updated['Unmanaged'], previous['Unmanaged']);
        expect(updated['CFBundleURLTypes'], [
          {
            'CFBundleURLName': 'Keep this group',
            'CFBundleURLSchemes': ['custom', 'fb2222'],
          },
          {
            'CFBundleURLSchemes': ['another'],
          },
        ]);
        for (final value in [
          'AppAddress',
          'AppChannel',
          'settings.example',
          channel,
        ]) {
          expect(jsonEncode(updated), isNot(contains(value)));
        }
        final plistBytes = plist.readAsBytesSync();
        expect(
          ascii.decode(plistBytes.take(6).toList()),
          binary ? 'bplist' : '<?xml ',
        );
        final sourceBytes = source.readAsBytesSync();
        final compiledBytes = bytecode.readAsBytesSync();
        await buildPlatforms(root, syncConfig: true);
        expect(plist.readAsBytesSync(), plistBytes);
        expect(source.readAsBytesSync(), sourceBytes);
        expect(bytecode.readAsBytesSync(), compiledBytes);
      },
    );
  }

  test('an empty patch URL removes it and still builds the EVC', () async {
    config.writeAsStringSync(
      jsonEncode({
        'AppAddress': 'https://api.example/v2',
        'AppChannel': '123',
        'PLATFORM_PATCH_URL': '',
      }),
    );
    plist.writeAsStringSync(
      PropertyListSerialization.stringWithPropertyList(previous),
    );
    await buildPlatforms(root, syncConfig: true);
    final updated = readPlist();
    expect(updated.containsKey('PlatformPatchURL'), isFalse);
    expect(updated['FacebookAppID'], '1111');
    expect(updated['FacebookClientToken'], 'previous-token');
    expect(updated['FacebookDisplayName'], 'Runner');
    expect(updated['CFBundleURLTypes'], previous['CFBundleURLTypes']);
    assertBytecodeConfig('https://api.example/v2', '123');
    expect(signed.existsSync(), isFalse);
  });

  test('configurations predating AppAddress and AppChannel keep the module defaults', () async {
    config.writeAsStringSync(jsonEncode({'PLATFORM_PATCH_URL': patch}));
    plist.writeAsStringSync(
      PropertyListSerialization.stringWithPropertyList(previous),
    );
    final original = source.readAsBytesSync();
    await buildPlatforms(root, syncConfig: true);
    expect(source.readAsBytesSync(), original);
    assertBytecodeConfig('https://old.example/api', 'old-channel');
  });

  test(
    'invalid config and compilation failures preserve existing files',
    () async {
      plist.writeAsStringSync(
        PropertyListSerialization.stringWithPropertyList(previous),
      );
      bytecode.writeAsBytesSync([10, 20, 30]);
      signed.writeAsBytesSync([40, 50]);
      appBytecode.writeAsBytesSync([60]);
      appSigned.writeAsBytesSync([70]);
      Future<void> assertFailedWithoutWriting() async {
        final files = [
          source,
          appSource,
          plist,
          bytecode,
          signed,
          appBytecode,
          appSigned,
          config,
        ];
        final originals = [for (final file in files) file.readAsBytesSync()];
        await expectLater(
          buildPlatforms(root, syncConfig: true),
          throwsA(anything),
        );
        for (var i = 0; i < files.length; i++) {
          expect(
            files[i].readAsBytesSync(),
            originals[i],
            reason: files[i].path,
          );
        }
      }

      for (final bad in [
        {...settings, 'AppAddress': ''},
        {...settings, 'AppChannel': ' '},
        {...settings, 'AppChannel': 123},
        {...settings, 'AppAddress': 'ftp://settings.example'},
        {...settings, 'AppAddress': 'relative/api'},
      ]) {
        config.writeAsStringSync(jsonEncode(bad));
        await assertFailedWithoutWriting();
      }
      config.writeAsStringSync(jsonEncode(settings));
      source.writeAsStringSync(
        '\nString broken() => missingIdentifier;\n',
        mode: FileMode.append,
      );
      await assertFailedWithoutWriting();
    },
  );
}
