import 'package:flutter_test/flutter_test.dart';
import 'package:hestia/build_info.dart';

void main() {
  test('a build that knows its commit reports version+hash', () {
    expect(formatAppVersion('0.6.20', '20', 'b941445'), '0.6.20+b941445');
    expect(formatAppVersion('0.6.20', '20', 'b941445-dirty'),
        '0.6.20+b941445-dirty');
  });

  test('without a hash it keeps the version code', () {
    expect(formatAppVersion('0.6.20', '20', ''), '0.6.20+20');
  });

  test('a plain test build has no hash', () {
    expect(buildHash, isEmpty);
    expect(appVersionLabel('1.0.0', '3'), '1.0.0+3');
  });
}
