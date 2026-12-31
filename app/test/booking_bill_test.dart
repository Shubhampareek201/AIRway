import 'package:airway/features/booking/presentation/order_statement.dart';
import 'package:airway/features/payment/presentation/order_bill.dart';
import 'package:airway/features/payment/presentation/order_money_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget page(Widget content, {double scale = 1}) => MaterialApp(
  home: Scaffold(
    body: MediaQuery(
      data: MediaQueryData(textScaler: TextScaler.linear(scale)),
      child: Align(
        alignment: Alignment.topCenter,
        child: SizedBox(width: 298, child: SingleChildScrollView(child: content)),
      ),
    ),
  ),
);

void main() {
  const refund = <String, dynamic>{
    'id': 8, 'booking_id': 42, 'gateway_amount': '300.01', 'wallet_amount': '0',
    'gateway_refund_id': 'rfnd_example', 'status': 'processed',
    'gateway_status': 'processed', 'online_step': 'bank_processing',
    'expected_credit_from': '2099-12-15', 'expected_credit_by': '2099-12-17',
    'can_confirm_receipt': true,
  };

  testWidgets('bank processing is not proof of receipt, even on a narrow bill', (tester) async {
    int? selected;
    await tester.pumpWidget(page(
      RefundRecord(refund, onConfirm: (r) => selected = r['id'] as int), scale: 1.75,
    ));
    expect(tester.takeException(), isNull);
    expect(find.text('₹300.01'), findsOneWidget);
    expect(find.text('Bank processing'), findsOneWidget);
    expect(find.textContaining('15 Dec – 17 Dec 2099'), findsOneWidget);
    expect(find.textContaining('Confirmed by you'), findsNothing);
    final button = find.text('I’ve received it');
    await tester.ensureVisible(button);
    await tester.tap(button);
    expect(selected, 8);
    await tester.pumpWidget(page(RefundRecord({
      ...refund, 'online_step': 'credited', 'customer_received_at': '2099-12-15T05:00:00Z',
    }, onConfirm: (_) => fail('already confirmed'))));
    expect(find.textContaining('Confirmed by you'), findsOneWidget);
    expect(find.textContaining('Estimated'), findsNothing);
    expect(button, findsNothing);
  });

  testWidgets('review keeps the wallet credit separate and hides the bank estimate', (tester) async {
    await tester.pumpWidget(page(RefundRecord({
      ...refund, 'online_step': 'review', 'status': 'failed',
      'wallet_amount': '50.00', 'wallet_status': 'credited',
    }, onConfirm: (_) => fail('under review'), onSupport: () {})));
    expect(find.textContaining('₹50.00 · Credited'), findsOneWidget);
    expect(find.text('Refund under review'), findsOneWidget);
    expect(find.text('Get refund help'), findsOneWidget);
    expect(find.textContaining('Estimated'), findsNothing);
    expect(find.text('I’ve received it'), findsNothing);
  });

  testWidgets('advance shows exact online amount and later timing on narrow screens', (tester) async {
    await tester.pumpWidget(
      page(
        const BookingAmounts({
          'ready_for_advance': true,
          'money': {'due_now': '300.01', 'due_later': '700.02'},
        }),
        scale: 1.75,
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('Advance due now'), findsOneWidget);
    expect(find.text('₹300.01'), findsOneWidget);
    expect(find.text('Online only'), findsOneWidget);
    expect(find.text('₹700.02'), findsOneWidget);
    expect(find.text('After the completion OTP for each visit'), findsOneWidget);
  });

  testWidgets('one visit can be payable while another is for later', (tester) async {
    await tester.pumpWidget(
      page(
        const BookingAmounts({
          'appointment_groups': [
            {'ready_for_balance': true, 'cash_available': true},
            {'ready_for_balance': false},
          ],
          'money': {
            'paid': '300',
            'online_amount': '300',
            'balance_payable_now': '280',
            'due_now': '280',
            'due_later': '420',
          },
        }),
      ),
    );
    expect(find.text('₹300.00'), findsOneWidget);
    expect(find.text('₹280.00'), findsOneWidget);
    expect(find.text('₹420.00'), findsOneWidget);
    expect(find.text('Online, wallet or cash'), findsOneWidget);
  });

  testWidgets('cash review and online checks are separate from dues', (tester) async {
    await tester.pumpWidget(
      page(
        const BookingAmounts({
          'money': {'cash_pending': '250.25', 'checking': '349.75', 'due_now': '0', 'due_later': '0'},
        }),
      ),
    );
    expect(find.text('Confirm cash'), findsOneWidget);
    expect(find.text('Under verification'), findsOneWidget);
    expect(find.text('Pay now'), findsNothing);
    expect(find.text('Pay later'), findsNothing);
  });

  testWidgets('cash instructions cannot submit an online or wallet payment', (tester) async {
    int? result = -1;
    await tester.pumpWidget(
      page(
        Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await reviewPayment(
                context,
                stage: 'balance',
                title: 'Balance',
                due: 70000,
                available: 10000,
                cashAvailable: true,
                pending: null,
              );
            },
            child: const Text('Review'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pay in cash'));
    await tester.pumpAndSettle();
    expect(find.text('Pay ₹700.00 to your professional'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.text('Back to booking'));
    await tester.pumpAndSettle();
    expect(result, isNull);
  });

  testWidgets('bill uses the saved offer, mixed tax rates and approved extras', (tester) async {
    await tester.pumpWidget(
      page(
        const OrderBill({
          'id': 41,
          'subtotal': '1000',
          'discount_amount': '100',
          'tax_amount': '90',
          'total_amount': '990',
          'money': {'approved_extra_total': '50'},
          'items': [
            {'service_title': 'Repair', 'line_subtotal': '500', 'tax_rate': '5.00', 'tax_amount': '22.50'},
            {'service_title': 'Cleaning', 'line_subtotal': '500', 'tax_rate': '15', 'tax_amount': '67.50'},
          ],
        }),
      ),
    );
    expect(find.text('−₹100.00'), findsOneWidget);
    expect(find.text('₹900.00'), findsOneWidget);
    expect(find.text('₹90.00'), findsOneWidget);
    expect(find.text('₹990.00'), findsOneWidget);
    expect(find.text('₹1040.00'), findsOneWidget);
    await tester.tap(find.text('Tax by service'));
    await tester.pumpAndSettle();
    expect(find.text('5%'), findsOneWidget);
    expect(find.text('15%'), findsOneWidget);
    expect(find.text('₹67.50'), findsOneWidget);
  });

  testWidgets('expired checkout never prompts for stale money in the UI or export', (tester) async {
    const order = <String, dynamic>{
      'id': 48,
      'checkout_expired': true,
      'money': {'due_now': '300', 'due_later': '700', 'paid': '0', 'net_paid': '0'},
    };
    await tester.pumpWidget(page(const BookingAmounts(order)));
    expect(find.text('Nothing to pay'), findsOneWidget);
    final statement = orderStatement(order);
    expect(statement, contains('Checkout expired'));
    expect(statement, isNot(contains('Due now')));
    expect(statement, isNot(contains('Due later')));
  });
}
