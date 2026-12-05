import 'dart:convert';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

/// The number both people of a chat see on their phones. It is SHA-256 of the
/// two public keys in sorted order, so it does not matter who computes it; if
/// the server gave one of them a different key, the numbers differ.
///
/// Shown as six groups of five digits (about 99 bits of the hash).
String safetyNumber(String publicKeyA, String publicKeyB) {
  var first = base64Decode(publicKeyA);
  var second = base64Decode(publicKeyB);
  if (_compare(first, second) > 0) {
    final swap = first;
    first = second;
    second = swap;
  }
  final digest = SHA256Digest().process(
    Uint8List.fromList([...first, ...second]),
  );
  return List.generate(6, (group) {
    var value = 0;
    for (final byte in digest.sublist(group * 5, group * 5 + 5)) {
      // Reduced on every step: stays small enough for web integers.
      value = (value * 256 + byte) % 100000;
    }
    return value.toString().padLeft(5, '0');
  }).join(' ');
}

int _compare(List<int> left, List<int> right) {
  for (var i = 0; i < left.length && i < right.length; i += 1) {
    if (left[i] != right[i]) {
      return left[i] - right[i];
    }
  }
  return left.length - right.length;
}
