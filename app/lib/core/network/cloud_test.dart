import 'dart:async';
import 'dart:convert';
import 'package:airway/core/network/platform_io.dart';

import 'package:airway/core/network/auth_api.dart';

/// The free test server can take longer to wake than a normal API request.
/// Only poll the read-only health endpoint. Never retry a booking or payment.
class CloudTest {
  CloudTest._();

  static const enabled = bool.fromEnvironment('AIRWAY_CLOUD_TEST');

  static Future<void> waitUntilReady() async {
    final base = Uri.parse(AuthApi.baseUrl);
    if (base.scheme != 'https' ||
        !RegExp(r'^[a-z0-9-]+\.onrender\.com$').hasMatch(base.host) ||
        base.origin != AuthApi.baseUrl) {
      throw StateError('Invalid test server address.');
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    final watch = Stopwatch()..start();
    try {
      while (watch.elapsed < const Duration(seconds: 90)) {
        try {
          final request = await client.getUrl(base.resolve('/healthz/'));
          request.followRedirects = false;
          final response = await request.close().timeout(
            const Duration(seconds: 18),
          );
          final body = await utf8.decoder
              .bind(response)
              .join()
              .timeout(const Duration(seconds: 5));
          if (ready(response.statusCode, body)) return;
        } on HandshakeException {
          rethrow;
        } on IOException {
          // The instance might still be starting.
        } on TimeoutException {
          // The next attempt is a GET with no credentials.
        }
        await Future<void>.delayed(const Duration(seconds: 3));
      }
      throw TimeoutException('Test server unavailable');
    } finally {
      client.close(force: true);
    }
  }

  static bool ready(int status, String body) {
    if (status != HttpStatus.ok) return false;
    try {
      final data = jsonDecode(body);
      return data is Map &&
          data['service'] == 'airway-pilot' &&
          data['ready'] == true;
    } on FormatException {
      return false; // The sleeping host can serve a temporary HTML page.
    }
  }
}
