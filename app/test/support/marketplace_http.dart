import 'dart:io';
import 'dart:convert';

import 'package:airway/core/network/auth_api.dart';
import 'package:airway/core/storage/secure_session_storage.dart';
import 'package:airway/features/worker/data/worker_api.dart';
import 'package:airway/features/payment/data/payment_api.dart';
import 'package:airway/features/booking/data/booking_api.dart';
import 'package:airway/features/ratings/data/rating_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

// The widget test binding normally replaces HTTP. Permit only our local server.
class _Local extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.findProxy = (_) => 'DIRECT';
    return client;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('local transport through real Flutter data clients', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      FlutterSecureStorage.setMockInitialValues({});
      final root = Platform.environment['AIRWAY_QA_CASE']!;
      final demo = jsonDecode(File('$root/case.json').readAsStringSync());
      final origin = Uri.parse(AuthApi.baseUrl);
      expect(origin.host, '127.0.0.1');
      expect(origin.scheme, 'http');
      expect(origin.hasPort, isTrue);
      final b = demo['b'], order = demo['order'];
      final customer = await AuthApi.login(
        phone: demo['buyer'],
        password: demo['password'],
      );
      final worker = await AuthApi.login(
        phone: demo['pro'],
        password: demo['password'],
      );
      Future<void> use(Map<String, dynamic> session) =>
          SecureSessionStorage.saveSession(
            accessToken: session['access'],
            refreshToken: session['refresh'],
          );
      await use(customer);
      final advance = await PaymentApi.getPaymentStatus(b);
      expect(advance['status'], 'paid');
      expect(advance['amount'], '177.00');
      expect(advance['airway_order_id'], order);
      expect(advance['payment_stage'], 'advance');
      await use(worker);
      final offers = await WorkerApi.getJobOffers();
      expect(offers.single.workerPayout, 300);
      expect(offers.single.canAccept, isTrue);
      final id = await WorkerApi.acceptOffer(offers.single.id);
      expect((await WorkerApi.getAssignedJobs()).single['id'], id);
      await WorkerApi.markJobArrived(id);
      await use(customer);
      final start = await BookingApi.request(
        '/api/v1/bookings/$b/service-start-otp/',
        method: 'POST',
      );
      await use(worker);
      await WorkerApi.startJob(id, startOtp: start['code']);
      for (final step in ['before', 'after']) {
        await WorkerApi.uploadJobEvidence(
          id,
          stage: step,
          photo: File('$root/work.jpg'),
        );
      }
      expect((await WorkerApi.completeJob(id))['otp_required'], isTrue);
      await use(customer);
      final visits = await BookingApi.request('/api/v1/bookings/home-visits/');
      final code = visits['visits'][0]['completion_otp']['code'];
      await use(worker);
      await WorkerApi.completeJob(id, otp: code);
      await use(customer);
      final due = await BookingApi.request('/api/v1/bookings/orders/$order/');
      expect(due['balance_due'], '413.00');
      await use(worker);
      final report = await WorkerApi.recordCashReceived(id, '413.00');
      await use(customer);
      await PaymentApi.reviewCash(
        order,
        report['receipt']['id'],
        '413.00',
        confirmed: true,
      );
      final detail = await BookingApi.request(
        '/api/v1/bookings/orders/$order/',
      );
      expect(detail['money']['fully_paid'], isTrue);
      expect((await PaymentApi.getPaymentStatus(b))['status'], 'multiple');
      final reviewed = await RatingApi.submitRating(
        bookingId: b,
        rating: 5,
        ratingType: 'customer',
      );
      expect(reviewed.rating, 5);
    }, _Local());
  });
}
