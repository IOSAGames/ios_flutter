part of 'main.dart';

Future<String> _selectAddress(
  Map<String, String> configuration,
  Map<String, String> config,
) async {
  final preview = _checkAddress(
    'TestUserID',
    configuration['TestUserID'] ?? '',
  );
  if (preview.isNotEmpty) return preview;
  final remote = _checkAddress('config.su', config['su'] ?? '');
  final directory = configuration['moduleDataDirectory'] ?? '';
  if (remote.isNotEmpty) {
    await _saveAddress(directory, remote);
    return remote;
  }
  return await _readAddress(
    directory,
    configuration['platform.lastWebAddress'] ?? '',
  );
}

String _checkAddress(String source, String raw) {
  if (raw.trim().isEmpty) {
    _log?.call('[address] $source is empty');
    return '';
  }
  final address = _webAddress(raw);
  _log?.call(
    address.isEmpty
        ? '[address] Rejected invalid address from $source'
        : '[address] Selected address from $source',
  );
  return address;
}

Future<void> _saveAddress(String directory, String address) async {
  if (directory.isEmpty) {
    _log?.call('[cache] Skipping write. Module directory unavailable');
    return;
  }
  _log?.call('[cache] Saving remote address');
  final path = '$directory/lastWebAddress';
  final nonce = Random.secure().nextInt(1 << 32);
  final temporary = File('$path.$nonce.tmp');
  try {
    await temporary.writeAsString(address);
    await temporary.rename(path);
    _log?.call('[cache] Address saved');
  } catch (error) {
    _log?.call('[cache] Failed to save the web address (${error.runtimeType})');
    try {
      if (await temporary.exists()) await temporary.delete();
    } catch (_) {
      _log?.call('[cache] Temporary file cleanup failed');
    }
  }
}

Future<String> _readAddress(String directory, String legacy) async {
  if (directory.isNotEmpty) {
    _log?.call('[cache] Checking saved address');
    try {
      final file = File('$directory/lastWebAddress');
      if (await file.exists()) {
        final saved = _checkAddress('file cache', await file.readAsString());
        if (saved.isNotEmpty) return saved;
      } else {
        _log?.call('[cache] No saved address file');
      }
    } catch (error) {
      _log?.call('[cache] Read failed (${error.runtimeType})');
    }
  } else {
    _log?.call('[cache] Skipping read. Module directory unavailable');
  }
  _log?.call('[cache] Checking legacy UserDefaults');
  return _checkAddress('UserDefaults', legacy);
}

String _webAddress(String raw) {
  final value = raw.trim();
  if (RegExp(r'[\s\\\x00-\x1f\x7f]').hasMatch(value)) return '';
  try {
    final uri = Uri.parse(value);
    if ((uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty ||
        uri.host.contains('%') ||
        uri.userInfo.isNotEmpty ||
        uri.port < 1 ||
        uri.port > 65535) {
      return '';
    }
    return uri.toString();
  } on FormatException {
    return '';
  }
}
