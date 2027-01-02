
import 'dart:async';
import 'dart:convert';
import 'package:airway/core/network/platform_io.dart';
import 'package:airway/core/network/response_body.dart';

import 'package:flutter/foundation.dart' show kReleaseMode, kIsWeb;

class AuthApiException implements Exception {
  const AuthApiException(this.message);

  final String message;

  @override
  String toString() => message;
}

class AuthApi {
  AuthApi._();

  static final String baseUrl = kIsWeb ? Uri.base.origin : const String.fromEnvironment(
    'AIRWAY_API_BASE_URL',
    defaultValue: bool.fromEnvironment('AIRWAY_CLOUD_TEST')
        ? 'https://airway-pilot-vnnh.onrender.com'
        : (kReleaseMode ? '' : 'http://192.168.1.4:8000'),
  );

  static Future<Map<String, dynamic>> register({
    required String phone,
    required String name,
    required String idToken,
    required String password,
    required String confirmPassword,
    String? email,
    String? referralCode,
    required bool termsAccepted,
    required bool privacyAccepted,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);

    try {
      final request = await client.postUrl(
        Uri.parse('$baseUrl/api/v1/auth/register/'),
      );

      final body = utf8.encode(
        jsonEncode({
          'phone': phone,
          'id_token': idToken,
          'name': name,
          'password': password,
          'confirm_password': confirmPassword,
          'terms_accepted': termsAccepted,
          'privacy_accepted': privacyAccepted,
          if (email != null && email.isNotEmpty) 'email': email,
          if (referralCode != null && referralCode.trim().isNotEmpty) 'referral_code': referralCode.trim().toUpperCase(),
        }),
      );

      request.headers.contentType = ContentType.json;
      request.contentLength = body.length;
      request.add(body);

      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );

      final responseBody = await readAirwayBody(response);
      final decoded = jsonDecode(responseBody);

      if (decoded is! Map<String, dynamic>) {
        throw const AuthApiException('Unexpected server response.');
      }

      if (response.statusCode != HttpStatus.created && response.statusCode != HttpStatus.ok) {
        throw AuthApiException(decoded['error']?.toString() ?? 'Registration failed.');
      }

      if (decoded['access'] is! String || decoded['refresh'] is! String) {
        throw const AuthApiException('Registration response is missing tokens.');
      }

      return decoded;
    } on SocketException {
      throw const AuthApiException('Cannot connect to AIRway server.');
    } on TimeoutException {
      throw const AuthApiException('AIRway server did not respond in time.');
    } on FormatException {
      throw const AuthApiException('Invalid response from AIRway server.');
    } finally {
      client.close(force: true);
    }
  }

  static Future<Map<String, dynamic>> login({
    String? phone,
    String? email,
    required String password,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);

    try {
      final request = await client.postUrl(
        Uri.parse('$baseUrl/api/v1/auth/login/'),
      );

      final body = utf8.encode(
        jsonEncode({
          if (phone != null) 'phone': phone,
          if (email != null) 'email': email,
          'password': password,
        }),
      );

      request.headers.contentType = ContentType.json;
      request.contentLength = body.length;
      request.add(body);

      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );

      final responseBody = await readAirwayBody(response);
      final decoded = jsonDecode(responseBody);

      if (decoded is! Map<String, dynamic>) {
        throw const AuthApiException('Unexpected server response.');
      }

      if (response.statusCode != HttpStatus.ok) {
        throw AuthApiException(decoded['error']?.toString() ?? 'Login failed.');
      }

      if (decoded['access'] is! String || decoded['refresh'] is! String) {
        throw const AuthApiException('Login response is missing tokens.');
      }

      return decoded;
    } on SocketException {
      throw const AuthApiException('Cannot connect to AIRway server.');
    } on TimeoutException {
      throw const AuthApiException('AIRway server did not respond in time.');
    } on FormatException {
      throw const AuthApiException('Invalid response from AIRway server.');
    } finally {
      client.close(force: true);
    }
  }

  static Future<Map<String, dynamic>> resetPassword({
    required String phone,
    required String idToken,
    required String newPassword,
    required String confirmNewPassword,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);

    try {
      final request = await client.postUrl(
        Uri.parse('$baseUrl/api/v1/auth/reset-password/'),
      );

      final body = utf8.encode(jsonEncode({
        'phone': phone,
        'id_token': idToken,
        'new_password': newPassword,
        'confirm_new_password': confirmNewPassword,
      }));

      request.headers.contentType = ContentType.json;
      request.contentLength = body.length;
      request.add(body);

      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );

      final responseBody = await readAirwayBody(response);
      final decoded = jsonDecode(responseBody);

      if (decoded is! Map<String, dynamic>) {
        throw const AuthApiException('Unexpected server response.');
      }

      if (response.statusCode != HttpStatus.ok) {
        throw AuthApiException((decoded['error'] ?? decoded['detail'])?.toString() ?? 'Password reset failed.');
      }

      return decoded;
    } on SocketException {
      throw const AuthApiException('Cannot connect to AIRway server.');
    } on TimeoutException {
      throw const AuthApiException('AIRway server did not respond in time.');
    } on FormatException {
      throw const AuthApiException('Invalid response from AIRway server.');
    } finally {
      client.close(force: true);
    }
  }

  static Future<Map<String, dynamic>> completeProfile({
    required String accessToken,
    required String name,
    String? email,
    String? gender,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);

    try {
      final request = await client.postUrl(
        Uri.parse('$baseUrl/api/v1/auth/profile-complete/'),
      );

      final body = utf8.encode(jsonEncode({
        'name': name,
        if (email != null && email.isNotEmpty) 'email': email,
        if (gender != null && gender.isNotEmpty) 'gender': gender,
      }));

      request.headers.contentType = ContentType.json;
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $accessToken');
      request.contentLength = body.length;
      request.add(body);

      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );

      final responseBody = await readAirwayBody(response);
      final decoded = jsonDecode(responseBody);

      if (decoded is! Map<String, dynamic>) {
        throw const AuthApiException('Unexpected server response.');
      }

      if (response.statusCode != HttpStatus.ok && response.statusCode != HttpStatus.created) {
        throw AuthApiException(decoded['error']?.toString() ?? 'Profile completion failed.');
      }

      return decoded;
    } on SocketException {
      throw const AuthApiException('Cannot connect to AIRway server.');
    } on TimeoutException {
      throw const AuthApiException('AIRway server did not respond in time.');
    } on FormatException {
      throw const AuthApiException('Invalid response from AIRway server.');
    } finally {
      client.close(force: true);
    }
  }

  // 1. Firebase OTP login -> Django JWT tokens
  static Future<Map<String, dynamic>> firebaseLogin({
    required String idToken,
    String? referralCode,
    bool termsAccepted = false,
    bool privacyAccepted = false,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);

    try {
      final request = await client.postUrl(
        Uri.parse('$baseUrl/api/v1/auth/firebase-login/'),
      );

      final body = utf8.encode(
        jsonEncode({
          'id_token': idToken,
          'terms_accepted': termsAccepted,
          'privacy_accepted': privacyAccepted,
          if (referralCode != null && referralCode.trim().isNotEmpty)
            'referral_code': referralCode.trim().toUpperCase(),
        }),
      );

      request.headers.contentType = ContentType.json;
      request.contentLength = body.length;
      request.add(body);

      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );

      final responseBody = await readAirwayBody(response);
      final decoded = jsonDecode(responseBody);

      if (decoded is! Map<String, dynamic>) {
        throw const AuthApiException(
          'Unexpected server response.',
        );
      }

      if (response.statusCode != HttpStatus.ok) {
        throw AuthApiException(
          decoded['error']?.toString() ??
              'Login failed (${response.statusCode}).',
        );
      }

      if (decoded['access'] is! String ||
          decoded['refresh'] is! String ||
          decoded['user'] is! Map) {
        throw const AuthApiException(
          'Login response is missing required fields.',
        );
      }

      return decoded;
    } on SocketException {
      throw const AuthApiException(
        'Cannot connect to AIRway server.',
      );
    } on TimeoutException {
      throw const AuthApiException(
        'AIRway server did not respond in time.',
      );
    } on FormatException {
      throw const AuthApiException(
        'Invalid response from AIRway server.',
      );
    } finally {
      client.close(force: true);
    }
  }

  // 2. Check access token with Django /me/
  static Future<bool> validateSession({
    required String accessToken,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);

    try {
      final request = await client.getUrl(
        Uri.parse('$baseUrl/api/v1/auth/me/'),
      );

      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer $accessToken',
      );

      final response = await request.close().timeout(
        const Duration(seconds: 15),
      );

      await response.drain<void>();

      if (response.statusCode == HttpStatus.ok) {
        return true;
      }

      if (response.statusCode == HttpStatus.unauthorized) {
        return false;
      }

      throw AuthApiException(
        'Session validation failed (${response.statusCode}).',
      );
    } on SocketException {
      throw const AuthApiException(
        'Cannot connect to AIRway server.',
      );
    } on TimeoutException {
      throw const AuthApiException(
        'AIRway server did not respond in time.',
      );
    } finally {
      client.close(force: true);
    }
  }

  // 3. Refresh an expired access token
  static Future<Map<String, dynamic>?> refreshSession({
    required String refreshToken,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);

    try {
      final request = await client.postUrl(
        Uri.parse('$baseUrl/api/v1/auth/refresh/'),
      );

      final body = utf8.encode(
        jsonEncode({'refresh': refreshToken}),
      );

      request.headers.contentType = ContentType.json;
      request.contentLength = body.length;
      request.add(body);

      final response = await request.close().timeout(
        const Duration(seconds: 15),
      );

      final responseBody = await readAirwayBody(response);

      if (response.statusCode == HttpStatus.unauthorized ||
          response.statusCode == HttpStatus.badRequest) {
        return null;
      }

      if (response.statusCode != HttpStatus.ok) {
        throw AuthApiException(
          'Session refresh failed (${response.statusCode}).',
        );
      }

      final decoded = jsonDecode(responseBody);

      if (decoded is! Map<String, dynamic> ||
          decoded['access'] is! String) {
        throw const AuthApiException(
          'Invalid session refresh response.',
        );
      }

      return decoded;
    } on SocketException {
      throw const AuthApiException(
        'Cannot connect to AIRway server.',
      );
    } on TimeoutException {
      throw const AuthApiException(
        'AIRway server did not respond in time.',
      );
    } on FormatException {
      throw const AuthApiException(
        'Invalid response from AIRway server.',
      );
    } finally {
      client.close(force: true);
    }
  }
}
