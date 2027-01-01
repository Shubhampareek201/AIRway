import 'package:airway/core/network/cloud_test.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('only the expected ready service may receive a session', () {
    const healthy = '{"service":"airway-pilot","ready":true}';
    expect(CloudTest.ready(200, healthy), isTrue);
    expect(CloudTest.ready(503, healthy), isFalse);
    expect(CloudTest.ready(200, '<html>Starting</html>'), isFalse);
    expect(
      CloudTest.ready(200, '{"service":"airway-pilot","ready":false}'),
      isFalse,
    );
    expect(CloudTest.ready(200, '{"service":"other","ready":true}'), isFalse);
  });
}
