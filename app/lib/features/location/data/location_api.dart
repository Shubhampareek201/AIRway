
import 'dart:convert';
import 'package:airway/core/network/platform_io.dart';
import 'package:airway/core/network/response_body.dart';

import 'package:airway/core/network/auth_api.dart';
import 'package:airway/core/storage/secure_session_storage.dart';

class LocationApi {
  LocationApi._();

  // Search, autocomplete and saved addresses can all encounter the same expiry.
  static final _refreshes = <String, Future<AuthSession>>{};

  static Future<AuthSession> _refresh(AuthSession expired) async {
    final current = await SecureSessionStorage.readSession();
    if (current == null) throw Exception('Please sign in again.');
    if (current.accessToken != expired.accessToken) {
      throw Exception('Session changed. Please retry.');
    }
    final refreshed = await AuthApi.refreshSession(refreshToken: current.refreshToken);
    final latest = await SecureSessionStorage.readSession();
    if (latest?.accessToken != current.accessToken) {
      throw Exception('Session changed. Please retry.');
    }
    if (refreshed == null) {
      await SecureSessionStorage.clearSession();
      throw Exception('Session expired. Please sign in again.');
    }
    final next = AuthSession(
      accessToken: refreshed['access'] as String,
      refreshToken: refreshed['refresh'] as String? ?? current.refreshToken,
    );
    await SecureSessionStorage.saveSession(
      accessToken: next.accessToken, refreshToken: next.refreshToken,
    );
    return next;
  }

  static Future<dynamic> request(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? data,
  }) async {
    final session = await SecureSessionStorage.readSession();

    if (session == null) {
      throw Exception('Please sign in again.');
    }

    // Each attempt has its own client, fully closed after
    // the response body has been read.
    Future<({int status, dynamic body})> call(
      String token,
    ) async {
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 10);

      try {
        final request = await client.openUrl(
          method,
          Uri.parse('${AuthApi.baseUrl}$path'),
        );

        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer $token',
        );

        if (data != null) {
          final bytes = utf8.encode(jsonEncode(data));
          request.headers.contentType = ContentType.json;
          request.contentLength = bytes.length;
          request.add(bytes);
        }

        final response = await request.close().timeout(
          const Duration(seconds: 15),
        );
        final text = await readAirwayBody(response);

        dynamic result;
        if (text.isNotEmpty) {
          result = jsonDecode(text);
        }

        return (status: response.statusCode, body: result);
      } finally {
        client.close(force: true);
      }
    }

    var result = await call(session.accessToken);

    if (result.status == 401) {
      final pending = _refreshes.putIfAbsent(
        session.accessToken, () => _refresh(session),
      );
      try {
        final next = await pending;
        result = await call(next.accessToken);
      } finally {
        if (identical(_refreshes[session.accessToken], pending)) {
          _refreshes.remove(session.accessToken);
        }
      }
    }

    if (result.status < 200 || result.status >= 300) {
      throw Exception(
        'AIRway request failed (${result.status}): '
        '${result.body}',
      );
    }

    return result.body;
  }

  static Future<List<Map<String, dynamic>>> addresses() async {
    final raw = await request('/api/v1/auth/addresses/');
    final rows = raw is List ? raw : (raw is Map ? raw['results'] : null);
    if (rows is! List) throw const FormatException('Invalid address list.');
    return rows.whereType<Map>().map((row) => Map<String, dynamic>.from(row)).toList();
  }

  static Future<Map<String, dynamic>> setDefault(Object? id) async {
    if (id == null) throw const FormatException('Missing address ID.');
    final result = await request('/api/v1/auth/addresses/$id/set-default/', method: 'POST');
    return Map<String, dynamic>.from(result as Map);
  }

  static Future<Map<String, dynamic>> coverage(double latitude, double longitude) async {
    final result = await request(
      '/api/v1/auth/locations/coverage/',
      method: 'POST',
      data: {
        'latitude': latitude.toStringAsFixed(6),
        'longitude': longitude.toStringAsFixed(6),
      },
    );
    return Map<String, dynamic>.from(result as Map);
  }

  static Future<Map<String, dynamic>> reverse(
    double latitude,
    double longitude,
  ) async {
    final path =
        '/api/v1/auth/locations/reverse/'
        '?lat=$latitude&lon=$longitude';

    final result = await request(path);
    return Map<String, dynamic>.from(result as Map);
  }

  static Future<List<dynamic>> cities() async {
    final result = await request('/api/v1/auth/cities/');
    return result as List<dynamic>;
  }

  static Future<List<dynamic>> zones(int cityId) async {
    final result = await request(
      '/api/v1/auth/zones/?city_id=$cityId',
    );
    return result as List<dynamic>;
  }

  static Future<Map<String, dynamic>> saveAddress(
    Map<String, dynamic> address,
  ) async {
    final result = await request(
      '/api/v1/auth/addresses/',
      method: 'POST',
      data: address,
    );
    return Map<String, dynamic>.from(result as Map);
  }
}
