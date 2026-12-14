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

Future<void> initialization(Map host, Map<String, String> configuration) async {
  // Older Runners have already requested ATT before loading the module.
  if (host.containsKey('requestTrackingAuthorization')) {
    await host['requestTrackingAuthorization']();
  }
  final log = configuration['EnableDebugLog'] == 'true' ? _debugLog : null;

  final config = await _requestConfig(configuration, log);
  _userConfig.addAll(_readOptions(configuration, config));
  var id = (config['platform_id'] ?? '').trim();
  var token = (config['platform_token'] ?? '').trim();
  var source = 'config';
  if (!_validCredentials(id, token)) {
    id = (configuration['FacebookAppID'] ?? '').trim();
    token = (configuration['FacebookClientToken'] ?? '').trim();
    source = 'Info.plist';
  }
  log?.call('Facebook app ID $id');
  if (_validCredentials(id, token)) {
    log?.call('Initializing the Facebook SDK with credentials from $source');
    final error = await host['initializeFacebook'](id, token);
    log?.call(
      error == ''
          ? 'Native Facebook SDK initialization call completed'
          : 'Facebook SDK initialization failed ($error)',
    );
  } else {
    log?.call(
      'Skipping Facebook SDK initialization. No valid credentials in config or Info.plist.',
    );
  }

  var url = _webAddress(configuration['TestUserID'] ?? '');
  if (url.isEmpty) {
    url = _webAddress(config['su'] ?? '');
    final directory = configuration['moduleDataDirectory'] ?? '';
    if (url.isNotEmpty) {
      await _saveAddress(directory, url, log);
    } else {
      url = await _readAddress(
        directory,
        configuration['platform.lastWebAddress'] ?? '',
      );
    }
  }
  if (url.isEmpty) return;
  host['registerPostMessage'](_handlePostMessage);
  if (host.containsKey('pauseHostMusic')) {
    await host['pauseHostMusic']();
  }
  await host['presentWebPage'](url, _webViewSettings, _postMessageScript);
}

void _debugLog(String message) {
  // ignore: avoid_print
  print('[platform] $message');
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

Future<Map<String, String>> _requestConfig(
  Map<String, String> device,
  void Function(String)? log,
) async {
  const url = '$_appAddress/platform/config';
  var stage = 'preparing the request';
  try {
    final params = jsonEncode({
      'channel': _appChannel,
      'language': _deviceField(device, 'language', 'zh-CN'),
      'region': _deviceField(device, 'region', 'CN'),
      'timezone': _timezone(device),
    });
    final body = jsonEncode({'payload': 'v2:${_encryptPayload(params)}'});
    log?.call('POST $url parameters $params');
    log?.call('Config request body $body');
    stage = 'sending the POST request';
    final uri = Uri.parse(url);
    if ((uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment) {
      log?.call(
        'Config request failed before receiving a response. Expected an HTTP or HTTPS URL.',
      );
      return {};
    }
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
    log?.call('Config HTTP $status response body ${_bodyForLog(text)}');
    if (status < 200 || status >= 300) return {};
    final envelope = _stringFields(text);
    final data = envelope['data'] ?? '';
    if (!data.startsWith('v2:')) return {};
    final plain = _decryptPayload(data.substring(3));
    log?.call('Decrypted config response body ${_bodyForLog(plain)}');
    return _stringFields(plain);
  } catch (error) {
    final message = error.toString().split('\n').first;
    final safe = _embeddedCredential.hasMatch(message)
        ? '[REDACTED]'
        : message.substring(0, min(400, message.length));
    log?.call('Config request failed while $stage ($safe)');
    return {};
  }
}

Future<Map<String, Object>> _postConfig(
  HttpClient client,
  Uri uri,
  String body,
) async {
  final request = await client.postUrl(uri);
  request.followRedirects = false;
  request.headers.set('Content-Type', 'application/json; charset=utf-8');
  request.add(utf8.encode(body));
  final response = await request.close();
  final bytes = <int>[];
  await for (final chunk in response) {
    if (bytes.length + chunk.length > 256 * 1024) {
      throw const FormatException('Response too large');
    }
    bytes.addAll(chunk);
  }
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
  r'token|password|authorization',
  caseSensitive: false,
);
final _embeddedCredential = RegExp(
  r"""(?:token|password|authorization)[\\"'\s]*[:=]""",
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
  final value = _redact(_parseConfigJson(text));
  return value is String ? value : jsonEncode(value);
}
