// The EVC runtime binds these declarations to the Runner at load time.
external List<int> randomBytes16();
external dynamic tryDecodeJson(String text);
external Future<Map<String, String>> readDeviceInfo();
external Map<String, String> startupValues();
external Future<Map<String, Object>> sendHttpsPost(
  String url,
  String contentType,
  String body,
);
external Future<void> prepareFacebook(String appId, String clientToken);
external Future<void> saveWebAddress(String url);
external void registerPostMessage(
  Map<String, Object> Function(Map<Object?, Object?>) dispatch,
);
external Future<void> presentWebPage(
  String url,
  Map<String, Object> settings,
  String script,
);
