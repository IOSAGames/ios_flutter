import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

// One bounded HTTP(S) exchange. The module owns the API and response protocol.
Future<Map<String, Object>> sendHttpPost(
  String address,
  String contentType,
  String body,
) async {
  final client = http.Client();
  try {
    return await _exchange(
      client,
      address,
      contentType,
      body,
    ).timeout(const Duration(seconds: 10));
  } on Exception catch (error) {
    return {
      'status': 0,
      'body': '',
      'error': error is FormatException
          ? error.message
          : error.runtimeType.toString(),
    };
  } finally {
    client.close();
  }
}

Future<Map<String, Object>> _exchange(
  http.Client client,
  String address,
  String contentType,
  String body,
) async {
  final uri = Uri.parse(address);
  if ((uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment) {
    throw const FormatException('Expected an HTTP or HTTPS URL');
  }
  final request = http.Request('POST', uri)
    ..followRedirects = false
    ..headers['Content-Type'] = contentType
    ..body = body;
  final response = await client.send(request);
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in response.stream) {
    if (bytes.length + chunk.length > 256 * 1024) {
      throw const FormatException('Response too large');
    }
    bytes.add(chunk);
  }
  return {
    'status': response.statusCode,
    'body': utf8.decode(bytes.takeBytes()),
  };
}
