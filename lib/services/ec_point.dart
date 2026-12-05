import 'dart:typed_data';

import 'package:pointycastle/export.dart';

/// Decodes an uncompressed P-256 public key and makes sure the point really is
/// on the curve. pointycastle does not check that, and ECDH with a point of
/// another curve leaks bits of our private key (invalid-curve attack).
///
/// P-256 has cofactor 1, so "on the curve and not infinity" is enough.
/// Throws [ArgumentError] for anything else.
ECPoint decodeP256PublicKey(ECCurve curve, Uint8List bytes) {
  if (bytes.length != 65 || bytes[0] != 0x04) {
    throw ArgumentError('Invalid public key');
  }
  final point = curve.decodePoint(bytes);
  if (point == null || point.isInfinity) {
    throw ArgumentError('Invalid public key');
  }
  final x = point.x!;
  final y = point.y!;
  // Coordinates outside the field are rejected by decodePoint.
  final right = x * x * x + curve.a! * x + curve.b!;
  if ((y * y).toBigInteger() != right.toBigInteger()) {
    throw ArgumentError('Public key is not on the curve');
  }
  return point;
}
