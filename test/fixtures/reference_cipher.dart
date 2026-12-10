import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/export.dart';

class AesCbc {
  static final _random = Random.secure();

  static Uint8List _crypt(
    String secret,
    bool encrypt,
    Uint8List bytes,
    Uint8List iv,
  ) {
    final key = KeyParameter(
      Uint8List.fromList(sha256.convert(utf8.encode(secret)).bytes),
    );
    final cipher = PaddedBlockCipherImpl(
      PKCS7Padding(),
      CBCBlockCipher(AESEngine()),
    );
    cipher.init(
      encrypt,
      PaddedBlockCipherParameters(ParametersWithIV(key, iv), null),
    );
    return cipher.process(bytes);
  }

  static String encrypt(String secret, String text) {
    final iv = Uint8List.fromList(
      List.generate(16, (_) => _random.nextInt(256)),
    );
    final ciphertext = _crypt(secret, true, utf8.encode(text), iv);
    return base64Url.encode([...iv, ...ciphertext]).replaceAll('=', '');
  }

  static String decrypt(String secret, String ciphertext) {
    final bytes = base64Url.decode(base64Url.normalize(ciphertext));
    if (bytes.length < 32 || bytes.length % 16 != 0) {
      throw const FormatException('Invalid config envelope length');
    }
    return utf8.decode(
      _crypt(
        secret,
        false,
        Uint8List.sublistView(bytes, 16),
        Uint8List.sublistView(bytes, 0, 16),
      ),
    );
  }
}
