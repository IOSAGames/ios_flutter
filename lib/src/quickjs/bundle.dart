import 'dart:convert';

const platformBundleFormat = 'platform.quickjs.v1';

Map<String, String> decodePlatformBundle(List<int> bytes) {
  final bundle = jsonDecode(utf8.decode(bytes));
  if (bundle is! Map ||
      bundle['format'] != platformBundleFormat ||
      bundle['modules'] is! Map) {
    throw const FormatException('Unsupported QuickJS module bundle');
  }
  final modules = Map<String, String>.from(bundle['modules'] as Map);
  if (!modules.containsKey('main.js')) {
    throw const FormatException('Missing main.js');
  }
  return modules;
}
