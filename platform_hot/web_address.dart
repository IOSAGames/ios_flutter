part of 'main.dart';

Future<void> _saveAddress(
  String directory,
  String address,
  void Function(String)? log,
) async {
  if (directory.isEmpty) return;
  final path = '$directory/lastWebAddress';
  final nonce = Random.secure().nextInt(1 << 32);
  final temporary = File('$path.$nonce.tmp');
  try {
    await temporary.writeAsString(address);
    await temporary.rename(path);
  } catch (_) {
    log?.call('Failed to save the web address');
    try {
      if (await temporary.exists()) await temporary.delete();
    } catch (_) {
      // The directory may have become inaccessible.
    }
  }
}

Future<String> _readAddress(String directory, String legacy) async {
  if (directory.isNotEmpty) {
    try {
      final file = File('$directory/lastWebAddress');
      if (await file.exists()) {
        final saved = _webAddress(await file.readAsString());
        if (saved.isNotEmpty) return saved;
      }
    } catch (_) {
      // Existing installations may only have the UserDefaults value.
    }
  }
  return _webAddress(legacy);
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
