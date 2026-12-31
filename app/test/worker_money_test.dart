import 'package:airway/core/localization/airway_locale.dart';
import 'package:airway/features/worker/presentation/widgets/worker_payout_account.dart';
import 'package:airway/features/worker/presentation/worker_earnings_overview.dart';
import 'package:airway/features/worker/presentation/worker_money.dart';
import 'package:airway/features/worker/presentation/worker_goals.dart';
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
  testWidgets('monthly targets show the next tier, completion and a direct shortcut', (tester) async {
    const data = {
      'monthly_eligible_jobs_count': 4, 'balance': '150.00',
      'milestones': [
        {'jobs': 5, 'reward': '300.00'}, {'jobs': 15, 'reward': '600.00'},
      ],
    };
    var opened = false;
    await tester.pumpWidget(phone(WorkerGoals(data, onOpen: () => opened = true), scale: 1.6));
    await tester.tap(find.text('1 more job for ₹300'));
    expect(opened, isTrue);
    await tester.pumpWidget(phone(WorkerGoals({...data, 'monthly_eligible_jobs_count': 16}), scale: 1.7));
    await tester.pumpAndSettle();
    expect(find.text('All monthly goals reached'), findsOneWidget);
    expect(find.text('₹600'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('earning details do not replace the tab scroll position with a boolean', (tester) async {
    final bucket = PageStorageBucket();
    Future<void> tab(bool history) async {
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: PageStorage(
        bucket: bucket,
        child: history ? ListView(
          key: const PageStorageKey('worker-2-1-all'),
          children: const [
            WorkerEarningRow({'id': 43, 'service_title': 'Job A', 'status': 'paid', 'net_amount': '510'}),
            WorkerEarningRow({'id': 44, 'service_title': 'Job B', 'status': 'paid', 'net_amount': '520'}),
            SizedBox(height: 900),
          ],
        ) : const SizedBox.shrink(),
      ))));
      await tester.pumpAndSettle();
    }
    await tab(true);
    await tester.tap(find.text('Job A'));
    await tester.pumpAndSettle();
    await tab(false);
    await tab(true);
    expect(tester.takeException(), isNull);
    expect(find.byType(ExpansionTile), findsNWidgets(2));
    await tester.drag(find.byType(ListView), const Offset(0, -90));
    await tester.pumpAndSettle();
    await tab(false);
    await tab(true);
    expect(tester.takeException(), isNull);
  });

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
    expect(find.text('Transfer to bank'), findsNothing);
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
