part of 'main.dart';

// SHA-256(UTF-8("ios-platform-api-v2")), the fixed v2 key.
final List<int> _key = base64.decode(
  'm27KvsF5/Tea2UHr3Q9/Yj37Wc84bumAiUQrEZgLSag=',
);

// AES S-box from FIPS 197, indexed by the unsigned input byte.
final List<int> _sbox = base64.decode(
  'Y3x3e/Jrb8UwAWcr/terdsqCyX36WUfwrdSir5ykcsC3/ZMmNj/3zDSl5fFx2DEV'
  'BMcjwxiWBZoHEoDi6yeydQmDLBobblqgUjvWsynjL4RT0QDtIPyxW2rLvjlKTFjP'
  '0O+q+0NNM4VF+QJ/UDyfqFGjQI+SnTj1vLbaIRD/89LNDBPsX5dEF8Snfj1kXRlz'
  'YIFP3CIqkIhG7rgU3l4L2+AyOgpJBiRcwtOsYpGV5HnnyDdtjdVOqWxW9Opleq4I'
  'unglLhymtMbo3XQfS72LinA+tWZIA/YOYTVXuYbBHZ7h+JgRadmOlJseh+nOVSjf'
  'jKGJDb/mQmhBmS0PsFS7Fg==',
);

// The interpreter boxes integer operands at dynamic call boundaries.
int _get(dynamic list, dynamic index) => list[index] as int;

void _set(List<int> list, int index, int value) {
  list[index] = value;
}

int _doubleByte(int x) => ((x << 1) & 255) ^ (x >= 128 ? 27 : 0);

int _pack(dynamic a, dynamic b, dynamic c, dynamic d) =>
    (a << 24) | (b << 16) | (c << 8) | d;

int _rotateRight(int word, int bits) =>
    (word >> bits) | ((word << (32 - bits)) & ((1 << 32) - 1));

int _subWord(int word) => _pack(
  _sbox[word >> 24],
  _sbox[(word >> 16) & 255],
  _sbox[(word >> 8) & 255],
  _sbox[word & 255],
);

List<int> _roundKeys() {
  List<int> keys = List<int>.filled(60, 0);
  var rcon = 1;
  for (var i = 0; i < 60; i++) {
    if (i < 8) {
      final p = i * 4;
      _set(keys, i, _pack(_key[p], _key[p + 1], _key[p + 2], _key[p + 3]));
    } else {
      var word = keys[i - 1];
      if (i % 8 == 0) {
        word = _subWord(_rotateRight(word, 24)) ^ (rcon << 24);
        rcon = _doubleByte(rcon);
      } else if (i % 8 == 4) {
        word = _subWord(word);
      }
      _set(keys, i, keys[i - 8] ^ word);
    }
  }
  return keys;
}

class _Rounds {
  _Rounds(this.inverse) {
    for (var i = 0; i < 256; i++) {
      final s = _sbox[i];
      if (inverse) {
        _set(substitution, s, i);
        final x2 = _doubleByte(i);
        final x4 = _doubleByte(x2);
        final x8 = _doubleByte(x4);
        _set(mix, s, _pack(x8 ^ x4 ^ x2, x8 ^ i, x8 ^ x4 ^ i, x8 ^ x2 ^ i));
      } else {
        _set(substitution, i, s);
        final x2 = _doubleByte(s);
        _set(mix, i, _pack(x2, s, s, x2 ^ s));
      }
    }
    if (inverse) {
      for (var i = 4; i < 56; i++) {
        final w = keys[i];
        _set(
          keys,
          i,
          mix[_sbox[w >> 24]] ^
              _rotateRight(mix[_sbox[(w >> 16) & 255]], 8) ^
              _rotateRight(mix[_sbox[(w >> 8) & 255]], 16) ^
              _rotateRight(mix[_sbox[w & 255]], 24),
        );
      }
    }
  }

  final bool inverse;
  final List<int> keys = _roundKeys();
  final List<int> substitution = List<int>.filled(256, 0);
  final List<int> mix = List<int>.filled(256, 0);

  int _column(List<int> state, int col, int step, bool last) {
    final a = state[col] >> 24;
    final b = (state[(col + step) & 3] >> 16) & 255;
    final c = (state[(col + 2) & 3] >> 8) & 255;
    final d = state[(col + 3 * step) & 3] & 255;
    if (last) {
      return _pack(
        _get(substitution, a),
        _get(substitution, b),
        _get(substitution, c),
        _get(substitution, d),
      );
    }
    return _get(mix, a) ^
        _rotateRight(_get(mix, b), 8) ^
        _rotateRight(_get(mix, c), 16) ^
        _rotateRight(_get(mix, d), 24);
  }

  List<int> block(List<int> input, int offset) {
    var state = <int>[];
    final firstKey = inverse ? 56 : 0;
    for (var col = 0; col < 4; col++) {
      final p = offset + col * 4;
      state.add(
        _pack(input[p], input[p + 1], input[p + 2], input[p + 3]) ^
            keys[firstKey + col],
      );
    }
    final step = inverse ? 3 : 1;
    for (var round = 1; round <= 14; round++) {
      final key = 4 * (inverse ? 14 - round : round);
      final next = <int>[];
      for (var col = 0; col < 4; col++) {
        next.add(_column(state, col, step, round == 14) ^ keys[key + col]);
      }
      state = next;
    }
    final result = <int>[];
    for (var i = 0; i < 16; i++) {
      result.add((state[i ~/ 4] >> (24 - 8 * (i % 4))) & 255);
    }
    return result;
  }
}

String _encryptPayload(String text) {
  final bytes = utf8.encode(text);
  final padding = 16 - bytes.length % 16;
  final rounds = _Rounds(false);
  final result = <int>[];
  result.addAll(bridge.randomBytes16());
  for (var offset = 0; offset < bytes.length + padding; offset += 16) {
    final block = <int>[];
    for (var i = 0; i < 16; i++) {
      final index = offset + i;
      if (index < bytes.length) {
        block.add(bytes[index] ^ result[index]);
      } else {
        block.add(padding ^ result[index]);
      }
    }
    result.addAll(rounds.block(block, 0));
  }
  return base64Url.encode(result).replaceAll('=', '');
}

String _decryptPayload(String encoded) {
  if (!RegExp(r'^[A-Za-z0-9_+/\-]+={0,2}$').hasMatch(encoded)) return '';
  final normalized = encoded.replaceAll('-', '+').replaceAll('_', '/');
  final padAt = normalized.indexOf('=');
  final digits = padAt < 0 ? normalized : normalized.substring(0, padAt);
  final remainder = digits.length % 4;
  if (remainder == 1 || (padAt >= 0 && normalized.length % 4 != 0)) return '';
  const alphabet =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  final last = alphabet.indexOf(digits.substring(digits.length - 1));
  if ((remainder == 2 && (last & 15) != 0) ||
      (remainder == 3 && (last & 3) != 0)) {
    return '';
  }
  final bytes = base64.decode(
    digits.padRight((digits.length + 3) ~/ 4 * 4, '='),
  );
  if (bytes.length < 32 || bytes.length % 16 != 0) return '';
  final result = <int>[];
  final rounds = _Rounds(true);
  for (var offset = 16; offset < bytes.length; offset += 16) {
    final block = rounds.block(bytes, offset);
    for (var i = 0; i < 16; i++) {
      result.add(block[i] ^ bytes[offset - 16 + i]);
    }
  }
  final int padding = result[result.length - 1];
  if (padding < 1 || padding > 16) return '';
  for (var i = 0; i < padding; i++) {
    if (result[result.length - 1 - i] != padding) return '';
  }
  final plain = result.sublist(0, result.length - padding);
  final text = utf8.decode(plain, allowMalformed: true);
  if (text.contains('\uFFFD')) {
    final check = utf8.encode(text);
    if (check.length != plain.length) return '';
    for (var i = 0; i < plain.length; i++) {
      if (check[i] != plain[i]) return '';
    }
  }
  return text;
}
