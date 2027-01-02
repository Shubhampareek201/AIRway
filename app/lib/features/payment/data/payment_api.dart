import 'dart:convert';
import 'package:airway/core/network/platform_io.dart';
import 'package:airway/core/network/response_body.dart';
import 'package:airway/core/network/auth_api.dart';
import 'package:airway/core/storage/secure_session_storage.dart';
import 'package:airway/features/wallet/wallet_policy.dart';

class PaymentApi {
  PaymentApi._();

  static Future<Map<String, dynamic>> _request(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? data,
  }) async {
    final session = await SecureSessionStorage.readSession();
    if (session == null) throw Exception('Please sign in again.');

    Future<({int status, dynamic body})> call(String token) async {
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
        if (response.statusCode == 401) return (status: 401, body: null);
        if (response.statusCode >= 500) {
          throw const AuthApiException('Payment status is unavailable. Check the order before paying again.');
        }
        try {
          return (status: response.statusCode, body: jsonDecode(text));
        } on FormatException {
          throw const AuthApiException('Unexpected payment response. Check the order before paying again.');
        }
      } finally {
        client.close(force: true);
      }
    }

    var result = await call(session.accessToken);
    if (result.status == 401) {
      final refreshed = await AuthApi.refreshSession(
        refreshToken: session.refreshToken,
      );
      if (refreshed == null) {
        await SecureSessionStorage.clearSession();
        throw Exception('Session expired. Please sign in again.');
      }
      final access = refreshed['access'] as String;
      await SecureSessionStorage.saveSession(
        accessToken: access,
        refreshToken:
            refreshed['refresh'] as String? ?? session.refreshToken,
      );
      result = await call(access);
    }
    final body = result.body;
    if (result.status < 200 || result.status >= 300 || body is! Map<String, dynamic>) {
      final message = body is Map ? body['detail'] : null;
      throw AuthApiException(message is String && message.length <= 200
          ? message
          : 'Could not confirm payment. Check the order before paying again.');
    }
    return body;
  }

  static Future<Map<String, dynamic>> checkPayment(int id) =>
      _request('/api/v1/payments/$id/check/', method: 'POST');

  static Future<Map<String, dynamic>> reviewCash(
    int orderId, String receiptId, String amount, {required bool confirmed}
  ) => _request(
    '/api/v1/payments/orders/$orderId/cash/$receiptId/',
    method: 'POST',
    data: {'decision': confirmed ? 'confirmed' : 'declined', 'expected_amount': amount},
  );

  static Future<Map<String, dynamic>> createOrderForParent(
    int orderId, {
    String walletAmount = '0.00',
    String? expectedAmount,
    String stage = 'advance',
    int? appointmentGroupId,
  }) async {
    final data = <String, dynamic>{
      'order_id': orderId,
      'wallet_amount': WalletPolicy.allows(stage) ? walletAmount : '0.00',
      if (expectedAmount != null) 'expected_amount': expectedAmount,
      'stage': stage,
    };
    if (appointmentGroupId != null) {
      data['appointment_group_id'] = appointmentGroupId;
    }
    return _request(
      '/api/v1/payments/create-order/',
      method: 'POST',
      data: data,
    );
  }

  static Future<Map<String, dynamic>> createExtraWorkPayment(
    int extraWorkId, {
    String? expectedAmount,
  }) {
    return _request(
      '/api/v1/payments/extra-work/$extraWorkId/create-order/',
      method: 'POST',
      data: {
        'wallet_amount': '0.00',
        if (expectedAmount != null) 'expected_amount': expectedAmount,
      },
    );
  }

  static Future<Map<String, dynamic>> verifyPayment({
    required String razorpayOrderId,
    required String razorpayPaymentId,
    required String razorpaySignature,
  }) async {
    final result = await _request(
      '/api/v1/payments/verify/',
      method: 'POST',
      data: {
        'razorpay_order_id': razorpayOrderId,
        'razorpay_payment_id': razorpayPaymentId,
        'razorpay_signature': razorpaySignature,
      },
    );

    return Map<String, dynamic>.from(result);
  }

  static Future<Map<String, dynamic>> getPaymentStatus(int bookingId, {int? paymentId}) {
    final query = paymentId == null ? '' : '?payment_id=$paymentId';
    return _request('/api/v1/payments/bookings/$bookingId/status/$query');
  }
}
