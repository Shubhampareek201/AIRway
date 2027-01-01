import 'dart:async';
import 'dart:convert';

/// The response header timeout does not cover a stalled response body.
/// Callers close their HttpClient in finally, including on a total timeout.
Future<String> readAirwayBody(
  Stream<List<int>> response, {
  Duration limit = const Duration(seconds: 25),
}) => utf8.decoder
    .bind(response)
    .join()
    .timeout(
      limit,
      onTimeout: () =>
          throw TimeoutException('AIRway took too long to respond.'),
    );
