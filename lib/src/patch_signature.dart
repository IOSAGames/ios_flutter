import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

const platformPublisherKey = 'aMt3rtInmpjhRquiFKqqVYvCAGk9K7uTKbW4p8bYNB8=';

/// A distributed file contains the EVC payload followed by its Ed25519 signature.
Future<Uint8List> verifySignedPatch(Uint8List file, String publisherKey) async {
  const signatureLength = 64;
  if (file.length <= signatureLength) {
    throw const FormatException('Missing EVC payload or publisher signature');
  }
  final boundary = file.length - signatureLength;
  final payload = Uint8List.sublistView(file, 0, boundary);
  final signature = Signature(
    Uint8List.sublistView(file, boundary),
    publicKey: SimplePublicKey(
      base64Decode(publisherKey),
      type: KeyPairType.ed25519,
    ),
  );
  if (!await Ed25519().verify(payload, signature: signature)) {
    throw const FormatException('Invalid EVC publisher signature');
  }
  return payload;
}
