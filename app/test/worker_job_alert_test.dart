import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:airway/features/notification/presentation/notification_list_screen.dart';
import 'package:airway/features/worker/presentation/job_offers_screen.dart';
import 'package:airway/features/worker/presentation/job_schedule.dart';
import 'package:airway/features/worker/presentation/offer_highlights.dart';
import 'package:flutter/material.dart';
import 'package:airway/core/storage/secure_session_storage.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class _Headers extends Fake implements HttpHeaders {
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}
}

class _Response extends StreamView<List<int>> implements HttpClientResponse {
  _Response(Object data) : super(Stream.value(utf8.encode(jsonEncode(data))));
  @override
  int get statusCode => 200;
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError(i.toString());
}

class _Request extends Fake implements HttpClientRequest {
  _Request(this.body);
  final Object body;
  @override
  final headers = _Headers();
  @override
  Future<HttpClientResponse> close() async => _Response(body);
}

class _Client extends Fake implements HttpClient {
  int accepts = 0;
  bool paged = false;
  bool unavailable = false;
  final pages = <int>[];
  @override
  Duration? connectionTimeout;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri uri) async {
    if (uri.path == '/api/v1/workers/jobs/') {
      return _Request([
        {'booking_id': 22, 'id': 777},
        {'booking_id': 17, 'id': 89},
      ]);
    }
    if (uri.path == '/api/v1/notifications/') {
      return _Request({
        'results': [
          {
            'id': 9,
            'type': 'worker_offer',
            'title': 'New Appointment',
            'body': 'Bridal Facial',
            'channel': 'in_app',
            'is_read': false,
            'created_at': DateTime.now().toIso8601String(),
            'data': {
              'offer_id': 6,
              'worker_payout': '1200.00',
              'eligible_reward_jobs': 1,
            },
          },
        ],
      });
    }
    if (uri.path == '/api/v1/notifications/9/mark-read/') return _Request({});
    if (method == 'POST') {
      expect(uri.path, '/api/v1/workers/offers/6/accept/');
      accepts++;
      // The accept endpoint returns a receipt with no offer id, booking or offered_at.
      return _Request({
        'status': 'accepted',
        'booking_status': 'assigned',
        'assignment_id': 89,
        'assigned_booking_ids': [17, 18],
        'order_id': 12,
      });
    }
    expect(uri.path, '/api/v1/workers/offers/');
    if (unavailable) throw const SocketException('private diagnostic');
    final page = int.parse(uri.queryParameters['page'] ?? '1');
    pages.add(page);
    if (paged && page == 1) {
      return _Request({'next': 'page2', 'results': []});
    }
    final now = DateTime.now();
    return _Request({
      'results': [
        {
          'id': 6,
          'booking': 17,
          'status': accepts == 0 ? 'pending' : 'accepted',
          'offered_at': now.toIso8601String(),
          'scheduled_at': now.add(const Duration(days: 1)).toIso8601String(),
          'service_title': 'Bridal Facial',
          'worker_payout': '1200.00',
          'eligible_reward_jobs': 1,
          'can_accept': accepts == 0,
          'can_decline': true,
        },
      ],
    });
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  testWidgets('requests page through empty tabs and return to the first page', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    await SecureSessionStorage.saveSession(accessToken: 'demo', refreshToken: 'demo');
    final client = _Client()..paged = true;
    await HttpOverrides.runZoned(() async {
      await tester.pumpWidget(const MaterialApp(home: JobOffersScreen()));
      await tester.pumpAndSettle();
      expect(find.text('No matches on this page'), findsOneWidget);
      await tester.tap(find.byTooltip('Next page'));
      await tester.pumpAndSettle();
      expect(find.text('Bridal Facial'), findsOneWidget);
      await tester.drag(find.byType(ListView).first, const Offset(0, -500));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Previous page'));
      await tester.pumpAndSettle();
      expect(client.pages, [1, 2, 1]);
      expect(find.text('Page 1'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    }, createHttpClient: (_) => client);
  });

  testWidgets(
    'worker can retry after a transport error without technical details',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      await SecureSessionStorage.saveSession(accessToken: 'demo', refreshToken: 'demo');
      final client = _Client()..unavailable = true;
      await HttpOverrides.runZoned(() async {
        await tester.pumpWidget(const MaterialApp(home: JobOffersScreen()));
        await tester.pumpAndSettle();
        expect(find.textContaining('diagnostic'), findsNothing);
        expect(find.text('Accept request'), findsNothing);
        client.unavailable = false;
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        expect(find.text('Bridal Facial'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      }, createHttpClient: (_) => client);
    },
  );

  for (final inbox in [false, true]) {
    testWidgets(
      'accept returns the assignment ID once without a null cast (inbox $inbox)',
      (tester) async {
        FlutterSecureStorage.setMockInitialValues({});
        await SecureSessionStorage.saveSession(accessToken: 'demo', refreshToken: 'demo');
        final client = _Client();
        int? accepted;
        await HttpOverrides.runZoned(() async {
          await tester.binding.setSurfaceSize(const Size(360, 760));
          addTearDown(() => tester.binding.setSurfaceSize(null));
          await tester.pumpWidget(
            MaterialApp(
              home: Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () async {
                      accepted = await Navigator.of(context).push<int>(
                        MaterialPageRoute(
                          builder: (_) => inbox
                              ? const NotificationListScreen(
                                  workerMode: true,
                                  canOpenHome: true,
                                )
                              : const JobOffersScreen(),
                        ),
                      );
                    },
                    child: const Text('Requests'),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('Requests'));
          await tester.pumpAndSettle();
          expect(find.text('Bridal Facial'), findsOneWidget);
          final pay = tester.widget<Text>(find.text('₹1,200'));
          expect(pay.style?.color, Colors.black);
          expect(pay.style?.fontWeight, FontWeight.w900);
          expect(pay.style?.fontSize, greaterThanOrEqualTo(24));
          expect(find.textContaining('+1'), findsOneWidget);
          if (inbox) {
            await tester.tap(find.text('New Appointment'));
            await tester.pumpAndSettle();
          }
          final accept = find.text('Accept request');
          await tester.ensureVisible(accept);
          await tester.pumpAndSettle();
          await tester.tap(accept);
          await tester.pumpAndSettle();
          expect(accepted, 89);
          expect(client.accepts, 1);
          expect(find.textContaining('Failed to accept'), findsNothing);
          if (!inbox) {
            accepted = null;
            await tester.tap(find.text('Requests'));
            await tester.pumpAndSettle();
            await tester.tap(find.text('Accepted  1'));
            await tester.pumpAndSettle();
            final view = find.text('View job');
            await tester.ensureVisible(view);
            await tester.pumpAndSettle();
            await tester.tap(view);
            await tester.pumpAndSettle();
            expect(accepted, 89);
            expect(client.accepts, 1);
          }
          expect(tester.takeException(), isNull);
        }, createHttpClient: (_) => client);
      },
    );
  }

  test('all upcoming jobs are ordered by instant without history or an arbitrary limit', () {
    final now = DateTime.utc(2027, 1, 1);
    final jobs = <JobRow>[
      for (final day in [9, 5, 2, 8, 3])
        {
          'id': day,
          'scheduled_at': '2027-01-0${day}T14:00:00+05:30',
          'status': 'assigned',
        },
      {'id': 6, 'scheduled_at': '2027-01-02T08:00:00Z', 'status': 'confirmed'},
      for (final status in [
        'completed',
        'cancelled',
        'expired',
        'rejected',
        'in_progress',
      ])
        {'id': 0, 'status': status},
      {'id': 11, 'status': 'assigned', 'arrived_at': '2027-01-01T00:00:00Z'},
    ];
    final active = activeJobs(jobs, now);
    expect(active.where(isWorking).length, 2);
    expect(active.where(awaitingVisit).map((j) => j['id']), [6, 2, 3, 5, 8, 9]);
    expect(active.length, 8);
  });

  testWidgets(
    'job clock updates only the remaining minutes and stops at the slot',
    (tester) async {
      final now = DateTime.utc(2027, 1, 1, 10);
      final start = now.add(const Duration(days: 1, hours: 2, minutes: 30));
      final clock = JobMinuteClock()..value = now;
      addTearDown(clock.dispose);
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: VisitCountdown(start, clock))),
      );
      expect(find.text('1 day 2 hrs 30 min left'), findsOneWidget);
      clock.value = now.add(const Duration(minutes: 1));
      await tester.pump();
      expect(find.text('1 day 2 hrs 29 min left'), findsOneWidget);
      clock.value = start.subtract(const Duration(seconds: 2));
      await tester.pump();
      expect(find.text('1 min left'), findsOneWidget);
      clock.value = start;
      await tester.pump();
      expect(find.text('Scheduled time reached'), findsOneWidget);
      expect(
        timeUntilVisit(start, start.add(const Duration(hours: 1))),
        'Scheduled time reached',
      );
    },
  );

  testWidgets('no reward claim with missing or invalid pay', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: JobPay(null, rewards: 1))),
    );
    expect(find.text('Service pay unavailable'), findsOneWidget);
    expect(find.textContaining('+1'), findsNothing);
  });
}
