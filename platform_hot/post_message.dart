part of 'main.dart';

const _postMessageScript = r'''
(function () {
  window.iosapp = window.iosapp || {};
  window.iosapp.postMessage = function (name, params) {
    if (typeof name !== 'string' || !name.trim()) return;
    if (typeof params === 'string') {
      try { params = JSON.parse(params); } catch (_) { return; }
    }
    params = params || {};
    if (typeof params !== 'object' || Array.isArray(params)) return;
    const envelope = {body: {name, parameters: params}};
    if (name === 'openWindow' && typeof params.url === 'string') envelope.requestedURL = params.url;
    window.webkit.messageHandlers.iosapp.postMessage(envelope);
  };
})();
''';

Map<String, Object> _rejectMessage(String reason) {
  _log?.call('[bridge] Ignored postMessage. $reason');
  return {};
}

Map<String, Object> _handlePostMessage(Map<Object?, Object?> message) {
  _log?.call('[bridge] Validating postMessage');
  if (message['name'] is! String || message['parameters'] is! Map) {
    return _rejectMessage('Expected a name and parameter map');
  }
  final action = message['name'] as String;
  final params = message['parameters'] as Map;
  if (action == 'openWindow') {
    final target = params['url'];
    if (target is! String || target.isEmpty) {
      return _rejectMessage('openWindow requires a URL');
    }
    _log?.call('[bridge] Forwarding openURL for native validation');
    return {'command': 'openURL', 'url': target};
  }
  final raw = params['value'] ?? 0;
  if (raw is! num && raw is! String) {
    return _rejectMessage('Unsupported event value type');
  }
  final value = num.tryParse(raw.toString());
  if (value == null || !value.isFinite) {
    return _rejectMessage('Expected a finite event value');
  }
  final currency = params['currency'];

  final name = action.trim().toLowerCase();
  if (name.isEmpty) return _rejectMessage('Empty event name');
  final names = {
    'completeregistration': 'fb_mobile_complete_registration',
    'addtowishlist': 'fb_mobile_add_to_wishlist',
    'addtocart': 'fb_mobile_add_to_cart',
  };
  if (name == 'purchased' && (currency is! String || currency == '')) {
    return _rejectMessage('Purchase requires a currency');
  }
  final command = name == 'purchased' ? 'logPurchase' : 'logEvent';
  _log?.call('[bridge] Forwarding $command to Runner');
  return {
    'command': command,
    'name': names[name] ?? name,
    'value': value,
    'currency': currency is String ? currency : '',
  };
}
