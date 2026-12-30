import 'package:airway/core/localization/airway_locale.dart';
import 'package:airway/features/worker/presentation/widgets/worker_payout_account.dart';
import 'package:airway/features/worker/presentation/worker_earnings_overview.dart';
import 'package:airway/features/worker/presentation/worker_money.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget phone(Widget child, {double scale = 1}) => MaterialApp(
  home: Scaffold(
    body: MediaQuery(
      data: MediaQueryData(textScaler: TextScaler.linear(scale)),
      child: SingleChildScrollView(child: SizedBox(width: 292, child: child)),
    ),
  ),
);

Widget overview(JobPayout payout) => WorkerEarningsOverview(
  payout: payout,
  account: WorkerPayoutAccount(bank: null, onApply: (_) async {}),
  busy: false,
  onRequest: () {},
  onHistory: (_) {},
  onRetry: () {},
);

void main() {
  const enabled = {'can_request': true, 'minimum_amount': '500.00'};
  test('payout uses exact reviewed paise and all server gates', () {
    final p = JobPayout({'available': '500.01', 'pending': '899.99', 'earned': '750'}, enabled);
    expect(p.canRequest, isTrue);
    expect(p.expectedAmount, '500.01');
    expect(p.balance, '₹500.01');
    for (final value in ['499.99', '-1', '500.009', 'NaN', null]) {
      expect(JobPayout({'available': value}, enabled).canRequest, isFalse);
    }
    for (final reason in ['finance_review', 'bank_required', 'requested', 'locked']) {
      expect(JobPayout({'available': '501'}, {...enabled, 'lock_reason': reason}).canRequest, isFalse);
    }
    for (final field in ['cod_remittance_due', 'reserved']) {
      expect(JobPayout({'available': '501', field: '0.01'}, enabled).canRequest, isFalse);
    }
  });

  testWidgets('compact overview keeps held service price out of worker pay', (tester) async {
    final p = JobPayout(
      {
        'available': '10',
        'on_hold': '80',
        'on_hold_gross': '1000',
        'unpriced': 1,
        'weekly': '30',
        'pending': '90',
        'earned': '110',
        'cash_kept': '70',
        'bank_paid': '0',
      },
      {...enabled, 'can_request': false, 'locked': true, 'lock_reason': 'finance_review'},
    );
    await tester.pumpWidget(phone(overview(p), scale: 1.45));
    await tester.pumpAndSettle();
    expect(find.text('₹1,000'), findsNothing);
    expect(find.text('₹80'), findsOneWidget);
    expect(find.text('Request payout'), findsNothing);
    expect(find.text('Payouts paused for refund review.'), findsOneWidget);
    await tester.ensureVisible(find.text('All-time job earnings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('All-time job earnings'));
    await tester.pumpAndSettle();
    expect(find.text('Cash kept'), findsOneWidget);
    expect(find.text('₹70'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('history shows service pay, then cash and bank split on tap', (tester) async {
    await tester.pumpWidget(
      phone(
        const WorkerEarningRow({
          'service_title': 'AC cleaning',
          'status': 'available',
          'booking_id': 123,
          'net_amount': '10.00',
          'payout_before_offsets': '80.00',
          'cod_cash_retained_amount': '70',
          'payment_reference': 'internal',
          'hold_reason': 'private note',
          'created_at': '2026-12-30',
        }),
      ),
    );
    expect(find.text('₹80'), findsOneWidget);
    expect(find.text('₹10'), findsNothing);
    await tester.tap(find.text('AC cleaning'));
    await tester.pumpAndSettle();
    expect(find.text('₹70'), findsOneWidget);
    expect(find.text('₹10'), findsOneWidget);
    expect(find.textContaining('internal'), findsNothing);
    expect(find.textContaining('private note'), findsNothing);
  });

  testWidgets('online, failed, stale and reported receipts never invite cash again', (tester) async {
    var actions = 0;
    Future<void> show(Map<String, dynamic> state, {bool stale = false}) async {
      await tester.pumpWidget(
        phone(
          WorkerCollectionCard(
            cash: {'amount': '700.00', ...state},
            stale: stale,
            busy: false,
            onCash: () => actions++,
            onRefresh: () {},
          ),
          scale: 1.45,
        ),
      );
      await tester.pumpAndSettle();
    }

    await show({'status': 'available'});
    await tester.tap(find.text('I received cash'));
    expect(actions, 1);
    await show({'status': 'available', 'declined': true});
    expect(find.text('Resend cash report'), findsOneWidget);
    await show({'status': 'available'}, stale: true);
    expect(find.byType(FilledButton), findsNothing);
    for (final state in [
      {'status': 'awaiting_customer'},
      {'status': 'online_attempt', 'retry': true},
      {'status': 'online_attempt'},
      {'status': 'settled', 'method': 'online'},
      {'status': 'settled', 'method': 'wallet'},
      {'status': 'settled', 'method': 'cash'},
    ]) {
      await show(state);
      expect(find.byType(FilledButton), findsNothing);
    }
    expect(find.text('Cash confirmed'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Hindi payout and rewards fit narrow large-text screens', (tester) async {
    AirwayLocale.notifier.value = const Locale('hi');
    addTearDown(() => AirwayLocale.notifier.value = const Locale('en'));
    final p = JobPayout(
      {'available': '12345.67', 'reserved': '500', 'earned': '12845.67'},
      {
        'locked': true,
        'latest_request': {'status': 'pending', 'requested_at': '2026-12-30'},
      },
    );
    await tester.pumpWidget(
      phone(
        Column(
          children: [
            overview(p),
            const WorkerRewardRow({'type': 'referral_reward', 'amount': '150'}),
            const WorkerRewardRow({'type': 'withdrawal', 'amount': '75'}),
          ],
        ),
        scale: 1.6,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('+₹150'), findsOneWidget);
    expect(find.text('−₹75'), findsOneWidget);
    expect(find.text('₹500'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
