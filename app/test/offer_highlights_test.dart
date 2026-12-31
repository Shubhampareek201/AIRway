import 'package:airway/features/worker/data/worker_models.dart';
import 'package:airway/features/worker/presentation/offer_highlights.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

WorkerOffer sample({
  int jobs = 1,
  int metres = 4500,
  String status = 'pending',
}) => WorkerOffer.fromMap({
  'id': 55,
  'booking': 42,
  'status': status,
  'booking_status': status == 'withdrawn' ? 'cancelled' : 'pending',
  'offered_at': '2026-01-01T01:00:00Z',
  'scheduled_at': DateTime.now().add(const Duration(days: 1)).toIso8601String(),
  'worker_payout': '500.25',
  'distance_meters': metres,
  'eligible_reward_jobs': jobs,
  'appointment_group_message': '',
  'booking_notes': 'Please ring the bell',
  'customer_name': 'Dev',
});

Widget phone(WorkerOffer offer, {bool reduced = false}) => MaterialApp(
  home: Scaffold(
    body: MediaQuery(
      data: MediaQueryData(
        disableAnimations: reduced,
        textScaler: TextScaler.linear(1.4),
      ),
      child: SingleChildScrollView(
        child: SizedBox(
          width: 285,
          child: OfferHighlights(offer, animate: true),
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets(
    'small phone shows exact distance, payout and conditional reward progress',
    (tester) async {
      final offer = sample();
      await tester.pumpWidget(phone(offer));
      final label = tester.widget<Text>(find.text('4.5 KM'));
      expect(label.style!.fontWeight, FontWeight.w900);
      expect(label.style!.color, Colors.black);
      expect(find.text('₹500.25'), findsOneWidget);
      expect(find.textContaining('+1'), findsOneWidget);
      expect(find.byIcon(Icons.auto_awesome), findsNWidgets(2));
      expect(offer.bookingNotes, 'Please ring the bell');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('reduced motion leaves the reward readable without sparkles', (
    tester,
  ) async {
    await tester.pumpWidget(
      phone(sample(metres: 40000, jobs: 2), reduced: true),
    );
    expect(find.text('40 KM'), findsOneWidget);
    expect(find.byIcon(Icons.auto_awesome), findsNothing);
    expect(find.textContaining('+2'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('no reward for ineligible or withdrawn service', (tester) async {
    await tester.pumpWidget(phone(sample(metres: 98, jobs: 0)));
    expect(find.text('0.098 KM'), findsOneWidget);
    expect(find.byIcon(Icons.emoji_events_rounded), findsNothing);
    final closed = sample(status: 'withdrawn');
    expect(closed.cancelled, isTrue);
    await tester.pumpWidget(phone(closed));
    expect(find.byIcon(Icons.emoji_events_rounded), findsNothing);
  });
}
