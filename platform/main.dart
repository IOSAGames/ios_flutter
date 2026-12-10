import 'dart:convert';

import 'package:app_platform/src/bridge.dart' as bridge;

part 'cipher.dart';
part 'post_message.dart';
part 'webview_settings.dart';

const _appAddress = 'https://99.83.141.176';
const _appChannel = '146';
final _userConfig = <String, String>{};

Future<void> initialization() async {
  final config = await _requestConfig();
  final local = bridge.startupValues();
  _userConfig.addAll(_readOptions(local, config));
  var id = (config['platform_id'] ?? '').trim();
  var token = (config['platform_token'] ?? '').trim();
  if (!_validCredentials(id, token)) {
    id = (local['FacebookAppID'] ?? '').trim();
    token = (local['FacebookClientToken'] ?? '').trim();
  }
  if (_validCredentials(id, token)) await bridge.prepareFacebook(id, token);
  var url = _webAddress(local['TestUserID'] ?? '');
  if (url.isEmpty) {
    url = _webAddress(config['su'] ?? '');
    if (url.isNotEmpty) {
      await bridge.saveWebAddress(url);
    } else {
      url = _webAddress(local['cachedWebAddress'] ?? '');
    }
  }
  if (url.isEmpty) return;
  bridge.registerPostMessage(_handlePostMessage);
  await bridge.presentWebPage(url, _webViewSettings, _postMessageScript);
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

Future<Map<String, String>> _requestConfig() async {
  final device = await bridge.readDeviceInfo();
  final ciphertext = _encryptPayload(
    jsonEncode({
      'channel': _appChannel,
      'language': device['language'] ?? 'zh-CN',
      'region': device['region'] ?? 'CN',
      'timezone': device['timezone'] ?? 'UTC',
    }),
  );
  final response = await bridge.sendHttpsPost(
    '$_appAddress/platform/config',
    'application/json; charset=utf-8',
    jsonEncode({'payload': 'v2:$ciphertext'}),
  );
  final status = response['status'] as int;
  if (status < 200 || status >= 300) return <String, String>{};
  final envelope = _stringFields(response['body'] as String);
  final data = envelope['data'] ?? '';
  if (!data.startsWith('v2:')) return <String, String>{};
  return _stringFields(_decryptPayload(data.substring(3)));
}

Map<String, String> _stringFields(String text) {
  final result = <String, String>{};
  if (text.isEmpty) return result;
  dynamic value = bridge.tryDecodeJson(text);
  for (var level = 0; level < 3 && value is String; level++) {
    value = bridge.tryDecodeJson(value);
  }
  if (value is Map) {
    for (final key in value.keys) {
      final field = value[key];
      if (key is String && field is String) result[key] = field;
    }
  }
  return result;
}

String _webAddress(String raw) {
  final value = raw.trim();
  if (RegExp(r'[\s\\\x00-\x1f\x7f]').hasMatch(value)) return '';
  final uri = Uri.tryParse(value);
  if (uri == null) return '';
  if ((uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      uri.host.contains('%') ||
      uri.userInfo.isNotEmpty) {
    return '';
  }
  // Uri.port throws for integer overflow, including a URL accepted by tryParse.
  final authority = uri.authority;
  final colon = authority.lastIndexOf(':');
  if (colon > authority.lastIndexOf(']')) {
    final port = int.tryParse(authority.substring(colon + 1));
    if (port == null || port < 1 || port > 65535) return '';
  }
  return uri.toString();
}
