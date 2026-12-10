// Web builds only display HomePage. The native interpreter requires Dart FFI.
abstract class PlatformModule {
  static Future<PlatformModule> load(
    List<int> bytes,
    Map<String, String> configuration,
  ) => throw UnsupportedError('QuickJS requires a native platform');

  bool get handlesWebMessages;
  Future<void> initialization();
  Future<void> dispose();
}
