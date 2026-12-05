import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hestia/services/safety_number.dart';

String key(int fill) => base64Encode([4, ...List.filled(64, fill)]);

void main() {
  test('both sides get the same number', () {
    expect(safetyNumber(key(1), key(2)), safetyNumber(key(2), key(1)));
  });

  test('matches SHA-256 of the sorted keys computed independently', () {
    expect(safetyNumber(key(2), key(1)), '16057 45110 50031 16981 02176 57115');
  });

  test('another key gives another number', () {
    expect(safetyNumber(key(1), key(3)), isNot(safetyNumber(key(1), key(2))));
  });
}
