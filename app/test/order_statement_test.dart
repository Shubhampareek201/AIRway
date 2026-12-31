import 'package:airway/features/booking/presentation/order_statement.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('exports recorded demo prices, discount, tax and refund status', () {
    final text = orderStatement({
      'id': 42,
      'currency': 'INR',
      'status': 'partially_cancelled',
      'subtotal': '1000.00',
      'discount_amount': '100.00',
      'tax_amount': '45.00',
      'total_amount': '945.00',
      'items': [
        {
          'service': {'service_title': 'Demo cleaning'},
          'quantity': 1,
          'line_total': '1000.00',
          'booking_status': 'cancelled',
          'completion_otp': {'code': '731852'},
          'refunds': [
            {'id': 9, 'amount': '283.50', 'status': 'pending'},
          ],
        },
      ],
    });
    expect(text, contains('Demo cleaning × 1'));
    expect(text, contains('Refund #9: INR 283.50 (pending)'));
    expect(text, contains('Subtotal: INR 1000.00\nDiscount: INR 100.00\nTax: INR 45.00\nOrder total: INR 945.00'));
    expect(text, isNot(contains('731852')));
  });
  test('itemizes approved extras once and ignores rejected work', () {
    final text = orderStatement({
      'total_amount': '1000.00',
      'money': {'approved_extra_total': '236.00'},
      'items': [
        {'extra_work': [
          {'status': 'approved', 'id': 23, 'total_amount': '236.00',
            'tax_amount': '36.00', 'payment_status': 'paid', 'line_items': [
              {'description': 'Room', 'quantity': 2, 'line_total': '200.00'},
            ]},
          {'status': 'rejected', 'id': 24, 'total_amount': '500.00'},
        ]},
      ],
    });
    expect(text, contains('Room × 2 — INR 200.00'));
    expect(text, contains('Total including extras: INR 1236.00'));
    expect(text, isNot(contains('Extra work #24')));
  });
}
