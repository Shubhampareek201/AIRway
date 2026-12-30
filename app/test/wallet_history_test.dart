import 'package:airway/features/wallet/data/wallet_models.dart';
import 'package:airway/features/wallet/presentation/wallet_history.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

WalletTransactionModel entry(int id, String type, String amount, {String status = 'completed'}) =>
    WalletTransactionModel.fromMap({
      'id': id,
      'type': type,
      'amount': amount,
      'status': status,
      'description': 'Waiting for Razorpay',
      'reference_id': 'order_hidden',
      'created_at': '2026-12-28T14:45:00',
    });

Widget history(List<WalletTransactionModel> entries) => MaterialApp(
  home: Scaffold(
    body: CustomScrollView(slivers: [WalletHistory(transactions: entries)]),
  ),
);

void main() {
  testWidgets('shows only signed wallet movements and reveals time on tap', (tester) async {
    await tester.pumpWidget(
      history([
        entry(1, 'credit', '500.00'),
        entry(2, 'debit', '120.50'),
        entry(3, 'credit', '777.00', status: 'pending'),
        entry(4, 'debit', '888.00', status: 'failed'),
        entry(5, 'refund', '40.00'),
        entry(6, 'cashback', '2.75'),
        entry(7, 'promotional_credit', '100.00'),
      ]),
    );
    for (final amount in ['+₹500', '−₹120.50', '+₹40', '+₹2.75', '+₹100']) {
      expect(find.text(amount), findsOneWidget);
    }
    for (final hidden in ['777', '888', 'Razorpay', 'order_', 'Entry #', '28 Dec', 'Completed']) {
      expect(find.textContaining(hidden), findsNothing);
    }
    await tester.tap(find.text('Money used'));
    await tester.pumpAndSettle();
    expect(find.textContaining('28 Dec'), findsOneWidget);
    await tester.tap(find.text('Money used'));
    await tester.pumpAndSettle();
    expect(find.textContaining('28 Dec'), findsNothing);
  });

  testWidgets('holds and failed payments alone show the empty state', (tester) async {
    await tester.pumpWidget(
      history([
        entry(1, 'debit', '300.00', status: 'pending'),
        entry(2, 'credit', '700.00', status: 'failed'),
      ]),
    );
    expect(find.text('No wallet activity yet.'), findsOneWidget);
    expect(find.textContaining('₹'), findsNothing);
  });
}
