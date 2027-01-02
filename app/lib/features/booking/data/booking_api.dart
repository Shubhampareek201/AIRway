import 'dart:convert';
import 'package:airway/core/network/platform_io.dart';
import 'package:airway/core/network/response_body.dart';

import 'package:airway/core/network/auth_api.dart';
import 'package:airway/core/storage/secure_session_storage.dart';
import 'package:airway/features/booking/data/booking_models.dart';

class BookingApi {
  BookingApi._();

  static Future<Map<String, String>> getAuthHeaders() async {
    final session = await SecureSessionStorage.readSession();
    if (session == null) throw Exception('Please sign in again.');
    return {HttpHeaders.authorizationHeader: 'Bearer ${session.accessToken}'};
  }

  static Future<dynamic> request(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? data,
    Set<int> acceptedStatusCodes = const {},
  }) async {
    final session = await SecureSessionStorage.readSession();

    if (session == null) {
      throw Exception('Please sign in again.');
    }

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

    if ((result.status < 200 || result.status >= 300) &&
        !acceptedStatusCodes.contains(result.status)) {
      throw Exception(
        'AIRway request failed (${result.status}): ${result.body}',
      );
    }

    return result.body;
  }


  static Future<Map<String, dynamic>> getCart() async {
    final result = await request('/api/v1/bookings/cart/');
    return Map<String, dynamic>.from(result);
  }

  static Future<Map<String, dynamic>> addCartItem({
    required int serviceId,
    int? variantId,
    int quantity = 1,
    required List<Map<String, dynamic>> addonSelections,
    required Map<String, dynamic> formAnswers,
    Map<String, dynamic> categoryAnswers = const {},
    String notes = '',
  }) async {
    final data = <String, dynamic>{
      'service': serviceId,
      'quantity': quantity,
      'addon_selections': addonSelections,
      'form_answers': formAnswers,
      'category_answers': categoryAnswers,
      'notes': notes,
    };
    if (variantId != null) data['variant'] = variantId;
    final result = await request(
      '/api/v1/bookings/cart/',
      method: 'POST',
      data: data,
    );
    return Map<String, dynamic>.from(result);
  }

  static Future<Map<String, dynamic>> uploadCartItemIssuePhoto({
    required int itemId,
    required File photo,
  }) async {
    final session = await SecureSessionStorage.readSession();
    if (session == null) throw Exception('Please sign in again.');

    Future<({int status, dynamic body})> call(String token) async {
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 10);
      try {
        final boundary = 'AIRway${DateTime.now().microsecondsSinceEpoch}';
        final request = await client.postUrl(
          Uri.parse('${AuthApi.baseUrl}/api/v1/bookings/cart/items/$itemId/issue-photo/'),
        );
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        request.headers.set(
          HttpHeaders.contentTypeHeader,
          'multipart/form-data; boundary=$boundary',
        );
        final filename = photo.uri.pathSegments.isEmpty
            ? 'issue-photo.jpg'
            : photo.uri.pathSegments.last.replaceAll('"', '');
        final extension = filename.toLowerCase().split('.').last;
        final mime = extension == 'png'
            ? 'image/png'
            : extension == 'webp'
                ? 'image/webp'
                : 'image/jpeg';
        final headerBytes = utf8.encode(
          '--$boundary\r\n'
          'Content-Disposition: form-data; name="photo"; filename="$filename"\r\n'
          'Content-Type: $mime\r\n\r\n',
        );
        final photoBytes = await photo.readAsBytes();
        final footerBytes = utf8.encode('\r\n--$boundary--\r\n');
        request.contentLength = headerBytes.length + photoBytes.length + footerBytes.length;
        request.add(headerBytes);
        request.add(photoBytes);
        request.add(footerBytes);
        final response = await request.close().timeout(const Duration(seconds: 30));
        final bodyText = await readAirwayBody(response);
        return (
          status: response.statusCode,
          body: bodyText.isEmpty ? null : jsonDecode(bodyText),
        );
      } finally {
        client.close(force: true);
      }
    }

    var result = await call(session.accessToken);
    if (result.status == 401) {
      final refreshed = await AuthApi.refreshSession(refreshToken: session.refreshToken);
      if (refreshed == null) {
        await SecureSessionStorage.clearSession();
        throw Exception('Session expired. Please sign in again.');
      }
      final access = refreshed['access'] as String;
      await SecureSessionStorage.saveSession(
        accessToken: access,
        refreshToken: refreshed['refresh'] as String? ?? session.refreshToken,
      );
      result = await call(access);
    }
    if (result.status < 200 || result.status >= 300) {
      throw Exception('Photo upload failed (${result.status}): ${result.body}');
    }
    return Map<String, dynamic>.from(result.body as Map);
  }

  static Future<Map<String, dynamic>> uploadCartItemFormPhoto({
    required int itemId,
    required String fieldKey,
    required File photo,
  }) async {
    final session = await SecureSessionStorage.readSession();
    if (session == null) throw Exception('Please sign in again.');

    Future<({int status, dynamic body})> call(String token) async {
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 10);
      try {
        final boundary = 'AIRway${DateTime.now().microsecondsSinceEpoch}';
        final request = await client.postUrl(
          Uri.parse('${AuthApi.baseUrl}/api/v1/bookings/cart/items/$itemId/form-photos/$fieldKey/'),
        );
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        request.headers.set(
          HttpHeaders.contentTypeHeader,
          'multipart/form-data; boundary=$boundary',
        );
        final filename = photo.uri.pathSegments.isEmpty
            ? 'issue-photo.jpg'
            : photo.uri.pathSegments.last.replaceAll('"', '');
        final extension = filename.toLowerCase().split('.').last;
        final mime = extension == 'png'
            ? 'image/png'
            : extension == 'webp'
                ? 'image/webp'
                : 'image/jpeg';
        final headerBytes = utf8.encode(
          '--$boundary\r\n'
          'Content-Disposition: form-data; name="photo"; filename="$filename"\r\n'
          'Content-Type: $mime\r\n\r\n',
        );
        final photoBytes = await photo.readAsBytes();
        final footerBytes = utf8.encode('\r\n--$boundary--\r\n');
        request.contentLength = headerBytes.length + photoBytes.length + footerBytes.length;
        request.add(headerBytes);
        request.add(photoBytes);
        request.add(footerBytes);
        final response = await request.close().timeout(const Duration(seconds: 30));
        final bodyText = await readAirwayBody(response);
        return (
          status: response.statusCode,
          body: bodyText.isEmpty ? null : jsonDecode(bodyText),
        );
      } finally {
        client.close(force: true);
      }
    }

    var result = await call(session.accessToken);
    if (result.status == 401) {
      final refreshed = await AuthApi.refreshSession(refreshToken: session.refreshToken);
      if (refreshed == null) {
        await SecureSessionStorage.clearSession();
        throw Exception('Session expired. Please sign in again.');
      }
      final access = refreshed['access'] as String;
      await SecureSessionStorage.saveSession(
        accessToken: access,
        refreshToken: refreshed['refresh'] as String? ?? session.refreshToken,
      );
      result = await call(access);
    }
    if (result.status < 200 || result.status >= 300) {
      throw Exception('Photo upload failed (${result.status}): ${result.body}');
    }
    return Map<String, dynamic>.from(result.body as Map);
  }

  static Future<void> removeCartItemFormPhoto(int itemId, String fieldKey) async {
    await request(
      '/api/v1/bookings/cart/items/$itemId/form-photos/$fieldKey/',
      method: 'DELETE',
    );
  }

  static Future<void> removeCartItemIssuePhoto(int itemId) async {
    await request(
      '/api/v1/bookings/cart/items/$itemId/issue-photo/',
      method: 'DELETE',
    );
  }

  static Future<Map<String, dynamic>> updateCartAddress(int? addressId) async {
    final result = await request(
      '/api/v1/bookings/cart/',
      method: 'PATCH',
      data: {'address_id': addressId},
    );
    return Map<String, dynamic>.from(result);
  }

  static Future<Map<String, dynamic>> updateCartScheduleMode(
    String scheduleMode,
  ) async {
    final result = await request(
      '/api/v1/bookings/cart/',
      method: 'PATCH',
      data: {'schedule_mode': scheduleMode},
    );
    return Map<String, dynamic>.from(result);
  }

  static Future<Map<String, dynamic>> updateCartItem({
    required int itemId,
    required Map<String, dynamic> data,
  }) async {
    final result = await request(
      '/api/v1/bookings/cart/items/$itemId/',
      method: 'PATCH',
      data: data,
    );
    return Map<String, dynamic>.from(result);
  }

  static Future<Map<String, dynamic>> deleteCartItem(int itemId) async {
    final result = await request(
      '/api/v1/bookings/cart/items/$itemId/',
      method: 'DELETE',
    );
    return Map<String, dynamic>.from(result);
  }

  static Future<Map<String, dynamic>> checkoutCart({
    required List<Map<String, dynamic>> items,
    String scheduleMode = 'separate',
    String groupMessage = '',
  }) async {
    final result = await request(
      '/api/v1/bookings/cart/checkout/',
      method: 'POST',
      data: {
        'vertical': 'services',
        'items': items,
        'schedule_mode': scheduleMode,
        'group_message': groupMessage,
      },
    );
    return Map<String, dynamic>.from(result);
  }

  static Future<Booking> createBooking({
    required int serviceId,
    int? variantId,
    required String bookingMode,
    required DateTime scheduledAt,
    DateTime? dropScheduledAt,
    required int addressId,
    List<int>? addonIds,
    Map<String, dynamic>? formResponses,
    String? notes,
  }) async {
    final data = <String, dynamic>{
      'service': serviceId,
      'booking_mode': bookingMode,
      'scheduled_at': scheduledAt.toUtc().toIso8601String(),
      'address_id': addressId,
    };

    if (variantId != null) {
      data['variant'] = variantId;
    }
    if (dropScheduledAt != null) {
      data['drop_scheduled_at'] = dropScheduledAt.toUtc().toIso8601String();
    }
    if (addonIds != null && addonIds.isNotEmpty) {
      data['addon_ids'] = addonIds;
    }
    if (formResponses != null && formResponses.isNotEmpty) {
      data['form_responses'] = formResponses;
    }
    if (notes != null && notes.isNotEmpty) {
      data['notes'] = notes;
    }

    final result = await request(
      '/api/v1/bookings/',
      method: 'POST',
      data: data,
    );

    return Booking.fromMap(Map<String, dynamic>.from(result));
  }

  static Future<List<Booking>> listBookings({String? status}) async {
    var path = '/api/v1/bookings/';
    if (status != null) {
      path += '?status=$status';
    }

    final result = await request(path);
    final list = result is List
        ? result
        : (result is Map ? result['results'] : null);

    if (list is! List) throw const FormatException('Unexpected booking list response');

    return list
        .whereType<Map>()
        .map((e) => Booking.fromMap(Map<String, dynamic>.from(e)))
        .toList();
  }

  static Future<List<Map<String, dynamic>>> listOrders() async {
    final result = await request('/api/v1/bookings/orders/');
    final list = result is List ? result : (result is Map ? result['results'] : null);
    if (list is! List) throw const FormatException('Unexpected order list response');
    return list.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
  }

  static Future<Map<String, dynamic>> trackBooking(int bookingId) async {
    final result = await request('/api/v1/bookings/$bookingId/track/');
    return Map<String, dynamic>.from(result);
  }

  static Future<Booking> getBooking(int id) async {
    final result = await request('/api/v1/bookings/$id/');
    return Booking.fromMap(Map<String, dynamic>.from(result));
  }

  static Future<Map<String, dynamic>> rescheduleBooking({
    required int bookingId,
    required DateTime scheduledAt,
    DateTime? dropScheduledAt,
    String? availabilitySlot,
  }) async {
    final data = <String, dynamic>{
      'availability_slot': ?availabilitySlot,
      'scheduled_at': scheduledAt.toUtc().toIso8601String(),
    };
    if (dropScheduledAt != null) {
      data['drop_scheduled_at'] = dropScheduledAt.toUtc().toIso8601String();
    }
    final result = await request(
      '/api/v1/bookings/$bookingId/reschedule/',
      method: 'POST',
      data: data,
    );
    return Map<String, dynamic>.from(result);
  }

  static Future<void> cancelBooking(int id, {
    String? reason,
    Map<String, dynamic>? reviewedRefunds,
    String? availabilitySlot,
  }) async {
    final data = <String, dynamic>{
      'availability_slot': ?availabilitySlot,
      'reviewed_refunds': ?reviewedRefunds,
    };
    if (reason != null && reason.isNotEmpty) {
      data['reason'] = reason;
    }

    await request(
      '/api/v1/bookings/$id/cancel/',
      method: 'POST',
      data: data,
    );
  }

  static Future<Map<String, dynamic>> cancelAppointmentGroup(int groupId, {
    Map<String, dynamic>? reviewedRefunds,
    String? availabilitySlot,
  }) async {
    final result = await request(
      '/api/v1/bookings/appointment-groups/$groupId/cancel/',
      method: 'POST',
      data: {
        'availability_slot': ?availabilitySlot,
        'reviewed_refunds': ?reviewedRefunds,
      },
    );
    return Map<String, dynamic>.from(result);
  }

  static Future<void> cancelRecurringPlan(int planId, {String? reason}) async {
    await request(
      '/api/v1/bookings/recurring-plans/$planId/cancel/',
      method: 'POST',
      data: {'reason': reason ?? ''},
    );
  }

  static Future<Map<String, dynamic>> rescheduleRecurringVisit({
    required int visitId,
    required DateTime scheduledAt,
  }) async {
    final result = await request(
      '/api/v1/bookings/recurring-visits/$visitId/reschedule/',
      method: 'POST',
      data: {'scheduled_at': scheduledAt.toUtc().toIso8601String()},
    );
    return Map<String, dynamic>.from(result);
  }

  static Future<Map<String, dynamic>> createRazorpayOrder(int bookingId) async {
    final result = await request(
      '/api/v1/payments/create-order/',
      method: 'POST',
      data: {'booking_id': bookingId},
    );

    return Map<String, dynamic>.from(result);
  }

  static Future<Map<String, dynamic>> checkSlotAvailability({
    required int serviceId,
    required DateTime scheduledAt,
    DateTime? dropScheduledAt,
    int? variantId,
    int? addressId,
    int quantity = 1,
    String bookingMode = 'scheduled',
    Map<String, dynamic> categoryAnswers = const {},
    int? excludeBookingId,
  }) async {
    final data = {
      'service': serviceId,
      'category_answers': categoryAnswers,
      'scheduled_at': scheduledAt.toUtc().toIso8601String(),
      'booking_mode': bookingMode,
      'quantity': quantity,
    };
    if (addressId != null) data['address_id'] = addressId;
    if (excludeBookingId != null) data['exclude_booking_id'] = excludeBookingId;

    if (dropScheduledAt != null) {
      data['drop_scheduled_at'] = dropScheduledAt.toUtc().toIso8601String();
    }
    if (variantId != null) {
      data['variant_id'] = variantId;
    }

    final result = await request(
      '/api/v1/bookings/check_availability/',
      method: 'POST',
      data: data,
      acceptedStatusCodes: const {409},
    );

    return Map<String, dynamic>.from(result);
  }

  static Future<Map<String, dynamic>> uploadDisputeEvidence({
    required int disputeId,
    required File photo,
    String note = '',
  }) async {
    final session = await SecureSessionStorage.readSession();
    if (session == null) throw Exception('Please sign in again.');

    Future<({int status, dynamic body})> call(String token) async {
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 10);
      try {
        final boundary = 'AIRway${DateTime.now().microsecondsSinceEpoch}';
        final request = await client.postUrl(
          Uri.parse('${AuthApi.baseUrl}/api/v1/bookings/disputes/$disputeId/evidence/'),
        );
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        request.headers.set(
          HttpHeaders.contentTypeHeader,
          'multipart/form-data; boundary=$boundary',
        );
        final filename = photo.uri.pathSegments.isEmpty
            ? 'dispute-evidence.jpg'
            : photo.uri.pathSegments.last.replaceAll('"', '');
        final extension = filename.toLowerCase().split('.').last;
        final mime = extension == 'png'
            ? 'image/png'
            : extension == 'webp'
                ? 'image/webp'
                : 'image/jpeg';
        final headerBytes = utf8.encode(
          '--$boundary\r\n'
          'Content-Disposition: form-data; name="file"; filename="$filename"\r\n'
          'Content-Type: $mime\r\n\r\n',
        );
        final photoBytes = await photo.readAsBytes();
        final noteBytes = utf8.encode(
          '\r\n--$boundary\r\n'
          'Content-Disposition: form-data; name="note"\r\n\r\n'
          '$note',
        );
        final footerBytes = utf8.encode('\r\n--$boundary--\r\n');
        request.contentLength = headerBytes.length + photoBytes.length +
            noteBytes.length + footerBytes.length;
        request.add(headerBytes);
        request.add(photoBytes);
        request.add(noteBytes);
        request.add(footerBytes);
        final response = await request.close().timeout(const Duration(seconds: 30));
        final bodyText = await readAirwayBody(response);
        return (
          status: response.statusCode,
          body: bodyText.isEmpty ? null : jsonDecode(bodyText),
        );
      } finally {
        client.close(force: true);
      }
    }

    var result = await call(session.accessToken);
    if (result.status == 401) {
      final refreshed = await AuthApi.refreshSession(refreshToken: session.refreshToken);
      if (refreshed == null) {
        await SecureSessionStorage.clearSession();
        throw Exception('Session expired. Please sign in again.');
      }
      final access = refreshed['access'] as String;
      await SecureSessionStorage.saveSession(
        accessToken: access,
        refreshToken: refreshed['refresh'] as String? ?? session.refreshToken,
      );
      result = await call(access);
    }
    if (result.status < 200 || result.status >= 300) {
      throw Exception('Evidence upload failed (${result.status}): ${result.body}');
    }
    return Map<String, dynamic>.from(result.body as Map);
  }

  static Future<Map<String, dynamic>> createDispute({
    required int bookingId,
    required String category,
    required String description,
    required String requestedOutcome,
  }) async {
    final result = await request(
      '/api/v1/bookings/disputes/',
      method: 'POST',
      data: {
        'booking_id': bookingId,
        'category': category,
        'description': description,
        'requested_outcome': requestedOutcome,
      },
    );
    return Map<String, dynamic>.from(result);
  }

  static Future<Map<String, dynamic>> respondToRework({
    required int disputeId,
    required bool accept,
  }) async {
    final result = await request(
      '/api/v1/bookings/disputes/$disputeId/rework-decision/',
      method: 'POST',
      data: {'decision': accept ? 'accept' : 'decline'},
    );
    return Map<String, dynamic>.from(result as Map);
  }

  static Future<List<Map<String, dynamic>>> getDisputes() async {
    final result = await request('/api/v1/bookings/disputes/');
    return (result as List)
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
  }

}