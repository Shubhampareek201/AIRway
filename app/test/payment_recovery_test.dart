import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:airway/core/network/response_body.dart';
import 'package:airway/core/widgets/airway_motion.dart';
import 'package:airway/features/payment/presentation/payment_result_screen.dart';
import 'package:airway/features/booking/presentation/booking_confirmation_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:airway/core/storage/secure_session_storage.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('stalled response body times out after headers', () async {
    final input = StreamController<List<int>>();
    addTearDown(input.close);
    input.add([65]);
    await expectLater(
      readAirwayBody(input.stream, limit: const Duration(milliseconds: 15)),
      throwsA(isA<TimeoutException>()),
    );
  });

  test('split UTF-8 money survives and invalid bytes fail safely', () async {
    final bytes = utf8.encode('₹177');
    expect(
      await readAirwayBody(
        Stream.fromIterable([bytes.take(1).toList(), bytes.skip(1).toList()]),
      ),
      '₹177',
    );
    await expectLater(
      readAirwayBody(Stream.value([255])),
      throwsFormatException,
    );
  });

  testWidgets(
    'small phone reduced motion receipt refresh is single flight and stays on the same payment',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final done = Completer<Map<String, dynamic>>();
      final reads = <(int, int?)>[];
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: true,
              textScaler: TextScaler.linear(1.4),
            ),
            child: child!,
          ),
          home: PaymentResultScreen(
            bookingId: 8,
            verificationResult: const {
              'booking_id': 8,
              'payment_id': 41,
              'status': 'pending',
              'amount': '177.00',
              'payment_stage': 'advance',
            },
            readStatus: (id, payment) {
              reads.add((id, payment));
              return done.future;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Awaiting confirmation'), findsOneWidget);
      expect(find.text('Booking advance'), findsOneWidget);
      expect(find.text('Paid at'), findsNothing);
      final button = find.text('Refresh status');
      await tester.scrollUntilVisible(
        button,
        160,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.tap(button);
      await tester.pump();
      expect(reads, [(8, 41)]);
      done.complete({
        'booking_id': 8,
        'status': 'paid',
        'payment_id': 41,
        'amount': '177.00',
        'payment_stage': 'advance',
      });
      await tester.pumpAndSettle();
      expect(find.text('Payment received'), findsOneWidget);
      expect(button, findsNothing);
      expect(find.text('View booking'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'tablet payment recovery hides technical errors and rejects another receipt',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1024, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      int calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: PaymentResultScreen(
            bookingId: 10,
            paymentId: 25,
            readStatus: (id, payment) async {
              switch (++calls) {
                case 1:
                  throw Exception('private gateway diagnostic');
                case 2:
                  return {'payment_id': 26, 'status': 'paid'};
                case 3:
                  return {'payment_id': 25, 'status': 'completed'};
                default:
                  return {'payment_id': 25, 'status': 'refunded'};
              }
            },
          ),
        ),
      );
      for (int i = 0; i < 3; i++) {
        await tester.pumpAndSettle();
        expect(find.text('Unable to check payment'), findsOneWidget);
        expect(find.textContaining('diagnostic'), findsNothing);
        expect(find.text('Payment received'), findsNothing);
        await tester.tap(find.text('Refresh status'));
      }
      await tester.pumpAndSettle();
      expect(find.text('Refund recorded'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'late response after leaving does not navigate or update disposed state',
    (tester) async {
      final done = Completer<Map<String, dynamic>>();
      await tester.pumpWidget(
        MaterialApp(
          home: PaymentResultScreen(
            bookingId: 5,
            readStatus: (_, _) => done.future,
          ),
        ),
      );
      expect(find.byType(AirSkeleton), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      done.complete({'booking_id': 5, 'status': 'paid'});
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'staged order never presents a single guessed payment or amount',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: PaymentResultScreen(
            bookingId: 5,
            paymentAmount: 50,
            readStatus: (_, _) async => {
              'status': 'multiple',
              'airway_order_id': 4,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Order payments'), findsOneWidget);
      expect(find.textContaining('₹'), findsNothing);
      expect(find.text('View booking'), findsOneWidget);
    },
  );
  testWidgets(
    'review takes priority over a failed attempt and warns against another payment',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: PaymentResultScreen(
            bookingId: 5,
            verificationResult: {
              'status': 'failed',
              'check_state': 'review',
              'payment_id': 1,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Payment under review'), findsOneWidget);
      expect(find.textContaining('Do not pay again'), findsOneWidget);
      expect(find.text('Payment failed'), findsNothing);
    },
  );
  testWidgets(
    'receipt retry uses scoped GET and never resubmits checkout after an HTML error',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      await SecureSessionStorage.saveSession(accessToken: 'demo', refreshToken: 'demo');
      final client = _LocalClient();
      await HttpOverrides.runZoned(() async {
        await tester.pumpWidget(
          const MaterialApp(
            home: PaymentResultScreen(bookingId: 5, paymentId: 8),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Unable to check payment'), findsOneWidget);
        expect(find.textContaining('diagnostic'), findsNothing);
        await tester.tap(find.text('Refresh status'));
        await tester.pumpAndSettle();
        expect(find.text('Payment received'), findsOneWidget);
        expect(
          client.calls,
          List.filled(
            2,
            'GET /api/v1/payments/bookings/5/status/?payment_id=8',
          ),
        );
        expect(client.closed, 2);
      }, createHttpClient: (_) => client);
    },
  );

  testWidgets(
    'booking retry then two pay taps issue only one checkout and respect an already paid response',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      await SecureSessionStorage.saveSession(accessToken: 'demo', refreshToken: 'demo');
      const channel = MethodChannel('razorpay_flutter');
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final client = _LocalClient();
      await HttpOverrides.runZoned(() async {
        await tester.pumpWidget(
          const MaterialApp(home: BookingConfirmationScreen(bookingId: 5)),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('diagnostic'), findsNothing);
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        final button = find.text('Pay Now with Razorpay');
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        await tester.tap(button);
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(client.calls.where((c) => c.startsWith('POST')).toList(), [
          'POST /api/v1/payments/create-order/',
        ]);
        expect(calls, isNot(contains('open')));
        expect(find.text('Payment received'), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.text('View My Bookings'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }, createHttpClient: (_) => client);
    },
  );
}

class _LocalClient extends Fake implements HttpClient {
  final calls = <String>[];
  int closed = 0;
  @override
  Duration? connectionTimeout;
  @override
  Future<HttpClientRequest> openUrl(String method, Uri uri) async {
    calls.add('$method ${uri.path}${uri.hasQuery ? '?${uri.query}' : ''}');
    if (calls.length == 1) {
      return _LocalRequest('<html>private diagnostic</html>');
    }
    if (uri.path == '/api/v1/bookings/5/') {
      return _LocalRequest(
        jsonEncode({
          'id': 5,
          'service': 4,
          'service_title': 'Visit',
          'booking_mode': 'scheduled',
          'status': 'assigned',
          'scheduled_at': '2027-01-05T14:00:00+05:30',
        }),
      );
    }
    return _LocalRequest(
      jsonEncode({
        'payment_id': 8,
        'booking_id': 5,
        'status': 'paid',
        'already_paid': true,
        'stage_amount': '177.00',
        'amount': '177.00',
      }),
    );
  }

  @override
  void close({bool force = false}) {
    if (force) closed++;
  }
}

class _LocalHeaders extends Fake implements HttpHeaders {
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}
  @override
  set contentType(ContentType? value) {}
}

class _LocalRequest extends Fake implements HttpClientRequest {
  _LocalRequest(this.body);
  final String body;
  @override
  final headers = _LocalHeaders();
  @override
  set contentLength(int value) {}
  @override
  void add(List<int> data) {}
  @override
  Future<HttpClientResponse> close() async => _LocalResponse(body);
}

class _LocalResponse extends StreamView<List<int>>
    implements HttpClientResponse {
  _LocalResponse(String body) : super(Stream.value(utf8.encode(body)));
  @override
  int get statusCode => 200;
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.toString());
}
