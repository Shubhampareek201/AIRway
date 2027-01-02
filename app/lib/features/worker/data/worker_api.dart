import 'dart:async';
import 'dart:convert';
import 'package:airway/features/notification/data/job_alerts.dart';
import 'package:airway/core/network/platform_io.dart';
import 'package:airway/core/network/response_body.dart';
import 'package:airway/core/network/auth_api.dart';
import 'package:airway/core/storage/secure_session_storage.dart';
import 'package:airway/features/worker/data/worker_models.dart';

class AssignmentClosed implements Exception {
  const AssignmentClosed();
}

class BankRequestError implements Exception {
  const BankRequestError(this.status);
  final int status;
}

class WorkerApi {
  WorkerApi._();

  static Future<dynamic> _request(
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
    if (result.status == 404 && method == 'GET' && path.startsWith('/api/v1/workers/jobs/')) {
      throw const AssignmentClosed();
    }
    if (result.status < 200 || result.status >= 300) {
      if (path.contains('/payout-bank/') || data?.containsKey('bank_verification') == true) {
        throw BankRequestError(result.status);
      }
      throw Exception(
        'AIRway request failed (${result.status}): ${result.body}',
      );
    }
    return result.body;
  }

  static Future<Map<String, String>> getAuthHeaders() async {
    final session = await SecureSessionStorage.readSession();
    if (session == null) throw Exception('Please sign in again.');
    return {HttpHeaders.authorizationHeader: 'Bearer ${session.accessToken}'};
  }

  static Future<Map<String, dynamic>> workLocation(Map<String, dynamic>? proposed) async {
    final result = await _request('/api/v1/workers/work-location/',
        method: proposed == null ? 'GET' : 'POST', data: proposed);
    return Map<String, dynamic>.from(result as Map);
  }

  static Future<WorkerProfile> getMyProfile() async {
    final result = Map<String, dynamic>.from(
      await _request('/api/v1/workers/me/') as Map,
    );
    return WorkerProfile.fromMap(result);
  }

  static Future<WorkerBank> verifyBank(String account, String confirmation, String ifsc) async {
    final result = await _request(
      '/api/v1/workers/payout-bank/verify/',
      method: 'POST',
      data: {'account_number': account, 'confirm_account_number': confirmation, 'ifsc': ifsc},
    );
    final preview = WorkerBank.fromMap(result as Map);
    if (preview.verification?.isNotEmpty != true || preview.holder.trim().isEmpty ||
        preview.ifsc != ifsc || preview.last4 != account.substring(account.length - 4)) {
      throw const BankRequestError(422);
    }
    return preview;
  }

  static Future<WorkerProfile> updateMyProfile(Map<String, dynamic> data) async {
    final result = await _request('/api/v1/workers/me/', method: 'PATCH', data: data);
    return WorkerProfile.fromMap(Map<String, dynamic>.from(result as Map));
  }

  static Future<void> addService({
    required int serviceId,
    required List<String> capabilities,
  }) async {
    await _request(
      '/api/v1/workers/services/',
      method: 'POST',
      data: {'service': serviceId, 'capabilities': capabilities},
    );
  }

  static Future<void> removeService(int serviceId) async {
    await _request(
      '/api/v1/workers/services/$serviceId/',
      method: 'DELETE',
    );
  }

  static Future<List<WorkerOffer>> getJobOffers({int? focusOfferId}) async {
    return (await getJobOfferPage(focusOfferId: focusOfferId)).offers;
  }

  static Future<({List<WorkerOffer> offers, bool hasMore})> getJobOfferPage({
    int page = 1, int? focusOfferId,
  }) async {
    final result = await _request('/api/v1/workers/offers/${page == 1 ? '' : '?page=$page'}');
    final list = (result as Map)['results'] as List;

    final offers = list
        .whereType<Map>()
        .map((e) => WorkerOffer.fromMap(Map<String, dynamic>.from(e)))
        .toList();
    // A previously delivered alert can have moved beyond the first page.
    if (focusOfferId != null && offers.every((offer) => offer.id != focusOfferId)) {
      try {
        final row = await _request('/api/v1/workers/offers/$focusOfferId/');
        if (row is Map && row['id'] == focusOfferId) {
          offers.add(WorkerOffer.fromMap(Map<String, dynamic>.from(row)));
        }
      } catch (_) {
        // The invite may have expired or been withdrawn. Keep the live list usable.
      }
    }
    return (offers: offers, hasMore: result['next'] != null);
  }

  static Future<int> acceptOffer(int offerId) async {
    final result = await _request(
      '/api/v1/workers/offers/$offerId/accept/',
      method: 'POST',
    );
    // Accept returns an assignment receipt, not a serialized WorkerOffer.
    final id = result is Map ? int.tryParse('${result['assignment_id']}') : null;
    if (id == null || id <= 0) {
      throw const FormatException('Check Jobs for your assignment.');
    }
    unawaited(JobAlerts.clear(offerId));
    return id;
  }

  static Future<void> declineOffer(int offerId) async {
    await _request(
      '/api/v1/workers/offers/$offerId/decline/',
      method: 'POST',
    );
    unawaited(JobAlerts.clear(offerId));
  }

  static Future<void> withdrawOffer(int offerId) async {
    await _request(
      '/api/v1/workers/offers/$offerId/withdraw/',
      method: 'POST',
    );
  }

  static Future<Map<String, dynamic>> setJobLocationSharing(
    int assignmentId, {
    required bool enabled,
  }) async {
    final result = await _request(
      '/api/v1/workers/jobs/$assignmentId/location-sharing/',
      method: 'POST',
      data: {'enabled': enabled},
    );
    return Map<String, dynamic>.from(result as Map);
  }

  static Future<Map<String, dynamic>> updateJobLocation(
    int assignmentId, {
    required double latitude,
    required double longitude,
    double? accuracyMeters,
  }) async {
    final result = await _request(
      '/api/v1/workers/jobs/$assignmentId/location/',
      method: 'POST',
      data: {
        'latitude': latitude,
        'longitude': longitude,
        if (accuracyMeters != null) 'accuracy_m': accuracyMeters,
      },
    );
    return Map<String, dynamic>.from(result as Map);
  }

  static Future<Map<String, dynamic>> markJobArrived(
    int assignmentId, {
    double? latitude,
    double? longitude,
    double? accuracyMeters,
  }) async {
    final result = await _request(
      '/api/v1/workers/jobs/$assignmentId/arrived/',
      method: 'POST',
      data: {
        if (latitude != null && longitude != null) ...{
          'latitude': latitude,
          'longitude': longitude,
          if (accuracyMeters != null) 'accuracy_m': accuracyMeters,
        },
      },
    );
    return Map<String, dynamic>.from(result as Map);
  }

  static Future<Map<String, dynamic>> startJob(
    int assignmentId, {
    required String startOtp,
  }) async {
    final result = await _request(
      '/api/v1/workers/jobs/$assignmentId/start/',
      method: 'POST',
      data: {'start_otp': startOtp},
    );
    return Map<String, dynamic>.from(result as Map);
  }

  static Future<Map<String, dynamic>> requestStartOtpException(
    int assignmentId, {
    required String reason,
  }) async {
    final result = await _request(
      '/api/v1/workers/jobs/$assignmentId/start-otp-exception/',
      method: 'POST',
      data: {'reason': reason},
    );
    return Map<String, dynamic>.from(result as Map);
  }

  static Future<Map<String, dynamic>> completeJob(
    int assignmentId, {
    String? otp,
  }) async {
    final result = await _request(
      '/api/v1/workers/jobs/$assignmentId/complete/',
      method: 'POST',
      data: otp == null ? null : {'otp': otp},
    );
    return Map<String, dynamic>.from(result as Map);
  }

  static Future<Map<String, dynamic>> recordCashReceived(int assignmentId, String amount) async {
    final result = await _request(
      '/api/v1/workers/jobs/$assignmentId/cash-received/',
      method: 'POST',
      data: {'expected_amount': amount},
    );
    return Map<String, dynamic>.from(result as Map);
  }

  static Future<List<Map<String, dynamic>>> getAssignedJobs({bool history = false}) async {
    final result = await _request(history ? '/api/v1/workers/jobs/?include_cancelled=1' : '/api/v1/workers/jobs/');
    final list = result as List;
    return list.map((e) => Map<String, dynamic>.from(e)).toList();
  }

  static Future<Map<String, dynamic>> getJobDetail(int jobId) async {
    final result = await _request('/api/v1/workers/jobs/$jobId/');
    return Map<String, dynamic>.from(result as Map);
  }

  static Future<Map<String, dynamic>> uploadJobEvidence(
    int assignmentId, {
    required String stage,
    required File photo,
    String note = '',
    String captureSource = 'camera',
  }) async {
    final session = await SecureSessionStorage.readSession();
    if (session == null) throw Exception('Please sign in again.');

    Future<({int status, dynamic body})> call(String token) async {
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 10);
      try {
        final boundary = 'AIRwayEvidence${DateTime.now().microsecondsSinceEpoch}';
        final request = await client.postUrl(
          Uri.parse('${AuthApi.baseUrl}/api/v1/workers/jobs/$assignmentId/evidence/'),
        );
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        request.headers.set(
          HttpHeaders.contentTypeHeader,
          'multipart/form-data; boundary=$boundary',
        );
        final filename = photo.uri.pathSegments.isEmpty
            ? 'work-evidence.jpg'
            : photo.uri.pathSegments.last.replaceAll('"', '');
        final extension = filename.toLowerCase().split('.').last;
        final mime = extension == 'png'
            ? 'image/png'
            : extension == 'webp'
                ? 'image/webp'
                : 'image/jpeg';
        final headerBytes = utf8.encode(
          '--$boundary\r\n'
          'Content-Disposition: form-data; name="stage"\r\n\r\n'
          '$stage\r\n'
          '--$boundary\r\n'
          'Content-Disposition: form-data; name="capture_source"\r\n\r\n'
          '$captureSource\r\n'
          '--$boundary\r\n'
          'Content-Disposition: form-data; name="note"\r\n\r\n'
          '${note.replaceAll('\r', ' ').replaceAll('\n', ' ')}\r\n'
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
      throw Exception('Work photo upload failed (${result.status}): ${result.body}');
    }
    return Map<String, dynamic>.from(result.body as Map);
  }

  static Future<void> withdrawExtraWork(int bookingId, int proposalId) async {
    await _request(
      '/api/v1/workers/jobs/$bookingId/extra-work/',
      method: 'POST',
      data: {'action': 'withdraw', 'proposal_id': proposalId},
    );
  }

  static Future<Map<String, dynamic>> proposeExtraWork(
    int bookingId, {
    required String reason,
    required List<Map<String, dynamic>> items,
    required int additionalDurationMinutes,
  }) async {
    final result = await _request(
      '/api/v1/workers/jobs/$bookingId/extra-work/',
      method: 'POST',
      data: {
        'reason': reason,
        'line_items': items,
        'additional_duration_minutes': additionalDurationMinutes,
      },
    );
    return Map<String, dynamic>.from(result as Map);
  }

  static Future<Map<String, dynamic>> submitInspectionQuote(
    int assignmentId, {
    required List<Map<String, dynamic>> items,
    String notes = '',
  }) async {
    final result = await _request(
      '/api/v1/workers/jobs/$assignmentId/quote/',
      method: 'POST',
      data: {'items': items, 'notes': notes},
    );
    return Map<String, dynamic>.from(result as Map);
  }

  static Future<Map<String, dynamic>> startRepair(int assignmentId) async {
    final result = await _request(
      '/api/v1/workers/jobs/$assignmentId/start-repair/',
      method: 'POST',
      data: const {},
    );
    return Map<String, dynamic>.from(result as Map);
  }

  static Future<Map<String, dynamic>> getEarnings({int offset = 0}) async {
    final result = await _request(
      '/api/v1/workers/earnings/?offset=$offset',
    );
    if (result is! Map) {
      throw const FormatException('Unexpected earnings response');
    }
    return Map<String, dynamic>.from(result);
  }

  static Future<Map<String, dynamic>> requestEarningsWithdrawal(String bankVersion, {
    required String amount, required String expectedBalance, required int reviewedAfter, required bool demo,
  }) async {
    final result = await _request(
      '/api/v1/workers/earnings/',
      method: 'POST',
      // Legacy servers only understand expected_amount. Never let them
      // transfer a larger balance than the amount the worker confirmed.
      data: {'bank_version': bankVersion, 'amount': amount,
        'expected_balance': expectedBalance, 'expected_amount': amount,
        'instant_demo': demo, 'reviewed_after': reviewedAfter},
    );
    if (result is! Map) {
      throw const FormatException('Unexpected withdrawal response');
    }
    return Map<String, dynamic>.from(result);
  }

  static Future<Map<String, dynamic>> getMissionWallet({
    int transactionOffset = 0,
    int withdrawalOffset = 0,
  }) async {
    final query = Uri(queryParameters: {
      'money_only': '1',
      'transaction_offset': transactionOffset.toString(),
      'withdrawal_offset': withdrawalOffset.toString(),
    }).query;
    final result = await _request('/api/v1/workers/reward-wallet/?$query');
    if (result is! Map) {
      throw const FormatException('Unexpected mission wallet response');
    }
    return Map<String, dynamic>.from(result);
  }

  static Future<Map<String, dynamic>> requestMissionWithdrawal(
    String amount, {
    required String idempotencyKey,
    required String expectedBalance,
    required String bankVersion,
    required bool demo,
  }) async {
    final result = await _request(
      '/api/v1/workers/reward-wallet/',
      method: 'POST',
      data: {'amount': amount, 'idempotency_key': idempotencyKey, 'expected_balance': expectedBalance,
        'bank_version': bankVersion, 'instant_demo': demo},
    );
    return Map<String, dynamic>.from(result as Map);
  }

  static Future<List<Map<String, dynamic>>> getLeaves() async {
    final result = await _request('/api/v1/workers/leaves/');
    if (result is! List) throw const FormatException('Unexpected leave response');
    return result.whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item)).toList();
  }

  static Future<Map<String, dynamic>> requestLeave({
    required DateTime startAt,
    required DateTime endAt,
    String reason = '',
  }) async {
    final result = await _request(
      '/api/v1/workers/leaves/',
      method: 'POST',
      data: {
        'start_at': startAt.toUtc().toIso8601String(),
        'end_at': endAt.toUtc().toIso8601String(),
        'reason': reason,
      },
    );
    return Map<String, dynamic>.from(result as Map);
  }

  static Future<void> cancelLeave(int leaveId) async {
    await _request('/api/v1/workers/leaves/$leaveId/', method: 'DELETE');
  }

  static Future<List<Map<String, dynamic>>> getWorkerSchedules() async {
    final result = await _request('/api/v1/workers/schedules/');
    if (result is! List) {
      throw const FormatException('Unexpected working-hours response.');
    }
    return result.whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item)).toList();
  }

  static Future<List<Map<String, dynamic>>> updateWorkerSchedules(
    List<Map<String, dynamic>> schedules,
  ) async {
    final result = await _request(
      '/api/v1/workers/schedules/',
      method: 'PUT',
      data: {'schedules': schedules},
    );
    if (result is! List) {
      throw const FormatException('Unexpected working-hours response.');
    }
    return result.whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item)).toList();
  }

  static Future<bool> updateOnlineStatus(bool isOnline) async {
    final result = await _request(
      '/api/v1/workers/status/',
      method: 'POST',
      data: {'is_online': isOnline},
    );
    return (result as Map)['is_online'] as bool? ?? isOnline;
  }
}