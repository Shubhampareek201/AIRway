import 'package:airway/features/booking/presentation/order_statement.dart';
import 'package:airway/features/payment/data/customer_money.dart';
import 'package:airway/features/payment/presentation/order_money_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('payment checks lock only the relevant appointment or extra work', () {
    final attempts = [
      {'stage': 'balance', 'status': 'pending', 'appointment_group_id': 4, 'check_state': 'processing'},
      {'stage': 'extra_work', 'status': 'failed', 'extra_work_id': 7, 'check_state': 'review'},
      {'stage': 'advance', 'status': 'paid', 'check_state': 'checking'},
    ];
    expect(paymentOnHold(attempts, 'balance', groupId: 4), isTrue);
    expect(paymentOnHold(attempts, 'balance', groupId: 5), isFalse);
    expect(paymentOnHold(attempts, 'extra_work', extraId: 7), isTrue);
    expect(paymentOnHold(attempts, 'advance'), isFalse);
    expect(paymentSummary({'money': {'checking': '300.00', 'due_now': '0.00'}}),
        'Payment status pending');
  });

  test('cash awaiting review and expired holds are distinct from amounts due', () {
    expect(paymentSummary({'money': {'cash_pending': '70.00', 'fully_paid': false}}),
        'Review cash · ₹70.00');
    expect(paymentSummary({'money': {'checkout_expired': true}}), 'Checkout expired');
    expect(paymentSummary({'checkout_expiry_kind': 'payment_attempt', 'money': {'checkout_expired': true}}),
        'Payment status pending');
  });

  test('payments search matches exact order numbers, services and promotions', () {
    final order = <String, dynamic>{
      'id': 123, 'items': [{'service_title': 'AC Repair'}], 'campaigns': [{'name': 'Welcome'}],
    };
    expect(matchesPaymentSearch(order, '#123'), isTrue);
    expect(matchesPaymentSearch(order, '#12'), isFalse);
    expect(matchesPaymentSearch(order, ' repair '), isTrue);
    expect(matchesPaymentSearch(order, 'WELCOME'), isTrue);
  });

  test('wallet amounts use exact paise', () {
    expect(parsePaise('0.29'), 29);
    expect(parsePaise('.05'), 5);
    expect(parsePaise('10'), 1000);
    expect(decimalAmount(1001), '10.01');
    for (final raw in ['-1', '1.001', 'NaN', '1e3', '.', '1,000']) {
      expect(parsePaise(raw), isNull);
    }
  });

  test('statement shows refund routes only once and excludes private fields', () {
    final refund = {
      'id': 34, 'amount': '210.00', 'status': 'pending',
      'wallet_status': 'credited', 'wallet_amount': '56.00',
      'gateway_status': 'submitted', 'gateway_amount': '154.00',
      'gateway_refund_id': 'rfnd_demo', 'admin_note': 'private-note',
    };
    final statement = orderStatement({
      'id': 19, 'currency': 'INR', 'status': 'cancelled',
      'subtotal': '1100.00', 'discount_amount': '100.00', 'tax_amount': '0.00',
      'total_amount': '1000.00',
      'items': [
        {'service': {'service_title': 'Cleaning'}, 'quantity': 1,
          'line_total': '1000.00', 'booking_status': 'cancelled',
          'refunds': [refund], 'completion_otp': {'code': 'secret-code'}},
      ],
      'money': {'paid': '300.00', 'wallet_amount': '80.00', 'online_amount': '220.00',
        'refund_pending': '154.00', 'refunded': '56.00', 'net_paid': '244.00',
        'due_now': '0.00', 'due_later': '0.00', 'cancellation_fee': '90.00'},
      'refunds': [refund],
      'payments': [
        {'id': 7, 'stage': 'advance', 'amount': '300.00', 'status': 'paid',
          'transaction_id': 'pay_demo', 'raw_response': 'hidden-payload'},
      ],
    });
    expect('Refund #34'.allMatches(statement), hasLength(1));
    expect(statement, contains('₹56.00 · Credited'));
    expect(statement, contains('₹154.00 · Submitted'));
    expect(statement, contains('Net paid: INR 244.00'));
    expect(statement, contains('rfnd_demo'));
    expect(statement, contains('pay_demo'));
    for (final value in ['secret-code', 'private-note', 'hidden-payload']) {
      expect(statement, isNot(contains(value)));
    }
  });

  test('an individual paid appointment cannot hide remaining dues', () {
    expect(paymentSummary({
      'status': 'paid', 'advance_paid': true,
      'money': {'due_now': '0.00', 'due_later': '700.00', 'fully_paid': false},
    }), 'Due later ₹700.00');
  });

  for (final stage in ['advance', 'extra_work', 'legacy']) {
    testWidgets('$stage offers only the full online payment', (tester) async {
      int? selected;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) =>
        TextButton(onPressed: () async {
          selected = await reviewPayment(context, stage: stage, title: stage,
              due: 30000, available: 100000, pending: null);
        }, child: const Text('Review'))))));
      await tester.tap(find.text('Review'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(find.text('Use max'), findsNothing);
      expect(find.text('From AIRway wallet'), findsNothing);
      expect(find.text('Continue online · ₹300.00'), findsOneWidget);
      await tester.tap(find.text('Continue online · ₹300.00'));
      await tester.pumpAndSettle();
      expect(selected, 0);
    });
  }

  testWidgets('a pre-existing wallet advance is never resubmitted', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) =>
      TextButton(onPressed: () => reviewPayment(context, stage: 'advance', title: 'Advance',
          due: 30000, available: null, pending: {'amount': '300.00', 'wallet_amount': '100.00'}),
          child: const Text('Review'))))));
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('payment review caps wallet use and displays the exact online remainder', (tester) async {
    int? selected;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) =>
      TextButton(onPressed: () async {
        selected = await reviewPayment(context,
            stage: 'balance', title: 'Balance', due: 1000, available: 29, pending: null);
      }, child: const Text('Review'))))));
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '0.30');
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
    await tester.tap(find.text('Use max'));
    await tester.pumpAndSettle();
    expect(find.text('Continue online · ₹9.71'), findsOneWidget);
    await tester.tap(find.text('Continue online · ₹9.71'));
    await tester.pumpAndSettle();
    expect(selected, 29);
  });
}
