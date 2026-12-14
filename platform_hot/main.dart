import 'dart:convert';
import 'dart:io';
import 'dart:math';

part 'cipher.dart';
part 'post_message.dart';
part 'web_address.dart';
part 'webview_settings.dart';

const _appAddress = 'http://99.83.141.176/api';
const _appChannel = '146';
final _userConfig = <String, String>{};

// Each EVC runtime owns its clock and callbacks, including later web events.
final _clock = Stopwatch();
void Function(String)? _log;

void _debugLog(String message) {
  // ignore: avoid_print
  print('[platform] [hot +${_clock.elapsedMilliseconds}ms] $message');
}

Future<void> initialization(Map host, Map<String, String> configuration) async {
  if (configuration['EnableDebugLog'] == 'true') {
    _clock.start();
    _log = _debugLog;
  }
  _log?.call('[init] Starting platform initialization');
  // Older Runners have already requested ATT before loading the module.
  if (host.containsKey('requestTrackingAuthorization')) {
    _log?.call('[att] Requesting tracking authorization');
    final status = await host['requestTrackingAuthorization']();
    _log?.call(
      '[att] Authorization returned status=$status (${_trackingStatus(status)})',
    );
  } else {
    _log?.call('[att] Skipped. Legacy Runner handles authorization');
  }

  final config = await _requestConfig(configuration);
  _userConfig.addAll(_readOptions(configuration, config));
  _log?.call('[config] Applied ${_userConfig.length} user options');
  await _initializeFacebook(host, configuration, config);

  final url = await _selectAddress(configuration, config);
  if (url.isEmpty) {
    _log?.call('[init] Finished without WebView. No valid address');
    return;
  }
  _log?.call('[bridge] Registering postMessage handler');
  host['registerPostMessage'](_handlePostMessage);
  _log?.call('[bridge] postMessage handler registered');
  if (host.containsKey('pauseHostMusic')) {
    _log?.call('[music] Requesting host music pause');
    await host['pauseHostMusic']();
    _log?.call('[music] Host music pause accepted');
  } else {
    _log?.call('[music] Skipped. Runner has no pause capability');
  }
  _log?.call('[webview] Requesting presentation above the host');
  await host['presentWebPage'](url, _webViewSettings, _postMessageScript);
  _log?.call('[init] Finished. Runner accepted WebView presentation');
}

String _trackingStatus(dynamic status) {
  if (status == 0) return 'not determined';
  if (status == 1) return 'restricted';
  if (status == 2) return 'denied';
  if (status == 3) return 'authorized';
  return 'unknown';
}

Future<void> _initializeFacebook(
  Map host,
  Map<String, String> configuration,
  Map<String, String> config,
) async {
  _log?.call('[facebook] Checking remote credentials');
  var id = (config['platform_id'] ?? '').trim();
  var token = (config['platform_token'] ?? '').trim();
  var source = 'config';
  if (!_validCredentials(id, token)) {
    _log?.call(
      '[facebook] Missing or invalid remote credentials. Checking Info.plist',
    );
    id = (configuration['FacebookAppID'] ?? '').trim();
    token = (configuration['FacebookClientToken'] ?? '').trim();
    source = 'Info.plist';
  }
  if (!_validCredentials(id, token)) {
    _log?.call(
      '[facebook] Skipping Facebook SDK initialization. No valid credentials in config or Info.plist.',
    );
    return;
  }
  _log?.call(
    '[facebook] Initializing the Facebook SDK with credentials from $source',
  );
  final error = await host['initializeFacebook'](id, token);
  _log?.call(
    error == ''
        ? '[facebook] Native Facebook SDK initialization call completed'
        : '[facebook] Facebook SDK initialization failed ($error)',
  );
}

Map<String, String> _readOptions(
  Map<String, String> local,
  Map<String, String> config,
) {
  final values = <String, String>{};
  final privacy = local['PrivacyUrl'] ?? '';
  if (privacy.isNotEmpty) values['privacyurl'] = privacy;
  for (final key in config.keys) {
    if (key == 'privacyurl' ||
        RegExp(r'^player_info_(10|[1-9])$').hasMatch(key)) {
      values[key] = config[key]!;
    }
  }
  return values;
}

bool _validCredentials(String id, String token) =>
    RegExp(r'^[0-9]{10,}$').hasMatch(id) &&
    token.length >= 10 &&
    !RegExp(r'\s').hasMatch(token);

String _deviceField(Map<String, String> device, String key, String fallback) {
  final value = device[key];
  return value is String && value.isNotEmpty ? value : fallback;
}

String _timezone(Map<String, String> device) {
  final name = _deviceField(device, 'timezone', '');
  if (name.isNotEmpty && name != 'Local') return name;
  final offset = int.tryParse(_deviceField(device, 'offsetMinutes', ''));
  if (offset == null) return 'UTC';
  final hours = (offset.abs() ~/ 60).toString().padLeft(2, '0');
  final minutes = (offset.abs() % 60).toString().padLeft(2, '0');
  return 'UTC${offset < 0 ? '-' : '+'}$hours:$minutes';
}

Future<Map<String, String>> _requestConfig(Map<String, String> device) async {
  const url = '$_appAddress/platform/config';
  var stage = 'preparing the request';
  try {
    _log?.call('[config] Preparing channel, language, region and timezone');
    final params = jsonEncode({
      'channel': _appChannel,
      'language': _deviceField(device, 'language', 'zh-CN'),
      'region': _deviceField(device, 'region', 'CN'),
      'timezone': _timezone(device),
    });
    stage = 'validating the endpoint';
    final uri = Uri.parse(url);
    if ((uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment) {
      _log?.call(
        '[config] Config request failed before receiving a response. Expected an HTTP or HTTPS URL.',
      );
      return {};
    }
    _log?.call(
      '[config] POST ${uri.scheme}://${uri.authority}${uri.path} parameters $params',
    );
    stage = 'encrypting the request';
    final body = jsonEncode({'payload': 'v2:${_encryptPayload(params)}'});
    _log?.call('[config] Encrypted v2 payload. Config request body $body');
    stage = 'sending the POST request';
    _log?.call(
      '[config] Sending POST (timeout=10000ms, limit=256KiB, redirects disabled)',
    );
    final client = HttpClient();
    late Map<String, Object> response;
    try {
      response = await _postConfig(
        client,
        uri,
        body,
      ).timeout(const Duration(seconds: 10));
    } finally {
      client.close(force: true);
    }
    final status = response['status'] as int;
    final text = response['body'] as String;
    stage = 'processing the response (HTTP $status)';
    _log?.call(
      '[config] Config HTTP $status response body ${_bodyForLog(text)}',
    );
    if (status < 200 || status >= 300) {
      _log?.call(
        '[config] HTTP $status rejected. Continuing without remote config',
      );
      return {};
    }
    _log?.call('[config] Parsing response envelope');
    final envelope = _stringFields(text);
    final data = envelope['data'] ?? '';
    if (!data.startsWith('v2:')) {
      _log?.call(
        data.isEmpty
            ? '[config] Missing or empty data field'
            : '[config] Unsupported payload version',
      );
      return {};
    }
    stage = 'decrypting the v2 payload';
    _log?.call('[config] Decrypting v2 payload');
    final plain = _decryptPayload(data.substring(3));
    if (plain.isEmpty) {
      _log?.call('[config] Invalid or empty decrypted payload');
      return {};
    }
    stage = 'decoding the decrypted config';
    _log?.call('[config] Decrypted config response body ${_bodyForLog(plain)}');
    final fields = _stringFields(plain);
    _log?.call(
      fields.isEmpty
          ? '[config] No usable string fields in decrypted config'
          : '[config] Decoded ${fields.length} string fields',
    );
    return fields;
  } catch (error) {
    _log?.call(
      '[config] Config request failed while $stage (${error.runtimeType})',
    );
    return {};
  }
}

Future<Map<String, Object>> _postConfig(
  HttpClient client,
  Uri uri,
  String body,
) async {
  final request = await client.postUrl(uri);
  _log?.call('[config] Connected. Writing request body');
  request.followRedirects = false;
  request.headers.set('Content-Type', 'application/json; charset=utf-8');
  request.add(utf8.encode(body));
  final response = await request.close();
  _log?.call('[config] Received HTTP ${response.statusCode}. Reading response');
  final bytes = <int>[];
  await for (final chunk in response) {
    if (bytes.length + chunk.length > 256 * 1024) {
      _log?.call('[config] Response exceeds 256KiB limit');
      throw const FormatException('Response too large');
    }
    bytes.addAll(chunk);
  }
  _log?.call('[config] Received ${bytes.length} bytes. Decoding UTF-8');
  return {'status': response.statusCode, 'body': utf8.decode(bytes)};
}

dynamic _parseConfigJson(String text) {
  dynamic value = text;
  for (var level = 0; level < 4 && value is String; level++) {
    try {
      value = jsonDecode(value);
    } on FormatException {
      break;
    }
  }
  return value;
}

Map<String, String> _stringFields(String text) {
  final result = <String, String>{};
  final value = _parseConfigJson(text);
  if (value is Map) {
    for (final key in value.keys) {
      final field = value[key];
      if (key is String && field is String) result[key] = field;
    }
  }
  return result;
}

final _credentialKey = RegExp(
  r'token|password|authorization|secret|api[_-]?key|platform_id|url|^su$',
  caseSensitive: false,
);
final _embeddedCredential = RegExp(
  r"""https?://|(?:token|password|authorization|secret|api[_-]?key|platform_id)[\\"'\s]*[:=]""",
  caseSensitive: false,
);

dynamic _redact(dynamic value) {
  if (value is String && _embeddedCredential.hasMatch(value)) {
    return '[REDACTED]';
  }
  if (value is List) return [for (final field in value) _redact(field)];
  if (value is Map) {
    return {
      for (final key in value.keys)
        key: _credentialKey.hasMatch(key) ? '[REDACTED]' : _redact(value[key]),
    };
  }
  return value;
}

String _bodyForLog(String text) {
  if (text.isEmpty) return '(empty)';
  if (text.length > 2048) return '(omitted, ${text.length} characters)';
  final value = _redact(_parseConfigJson(text));
  return value is String ? value : jsonEncode(value);
}
