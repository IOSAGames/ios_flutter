import 'dart:io';

import 'package:dart_eval/dart_eval.dart';
import 'package:dart_eval/dart_eval_bridge.dart';

void main() {
  final compiler = Compiler();
  const string = BridgeTypeAnnotation(BridgeTypeRef(CoreTypes.string));
  const parameters = BridgeTypeAnnotation(
    BridgeTypeRef(CoreTypes.map, [
      string,
      BridgeTypeAnnotation(BridgeTypeRef(CoreTypes.object)),
    ]),
  );
  const completion = BridgeTypeAnnotation(
    BridgeTypeRef(CoreTypes.future, [
      BridgeTypeAnnotation(BridgeTypeRef(CoreTypes.voidType)),
    ]),
  );
  const methods = {
    'openWebView': [
      BridgeParameter('url', string, false),
      BridgeParameter('settings', parameters, false),
    ],
    'initializeFacebook': [
      BridgeParameter('appId', string, false),
      BridgeParameter('clientToken', string, false),
    ],
    'logFacebookEvent': [
      BridgeParameter('name', string, false),
      BridgeParameter('parameters', parameters, false),
    ],
  };
  for (final method in methods.entries) {
    compiler.defineBridgeTopLevelFunction(
      BridgeFunctionDeclaration(
        'package:ios_flutter/host_api.dart',
        method.key,
        BridgeFunctionDef(returns: completion, params: method.value),
      ),
    );
  }

  final directory = Directory('platform').absolute;
  final sources = {
    for (final file in directory.listSync(recursive: true).whereType<File>())
      if (file.path.endsWith('.dart'))
        file.uri.path.substring(directory.uri.path.length):
            file.readAsStringSync(),
  };
  final program = compiler.compile({'platform': sources});
  final asset = File('assets/platform.evc');
  asset.parent.createSync(recursive: true);
  asset.writeAsBytesSync(program.write());
  stdout.writeln('Generated ${asset.path}');
}
