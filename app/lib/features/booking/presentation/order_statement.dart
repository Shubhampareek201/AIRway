import 'dart:convert';
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:airway/features/payment/data/customer_money.dart';

String orderStatement(Map<String, dynamic> order) {
  final currency = order['currency'] ?? 'INR';
  final items = moneyRows(order['items']);
  final money = moneySummary(order);
  final payments = paymentHistory(order);
  final refunds = order['refunds'] is List
      ? moneyRows(order['refunds'])
      : [for (final item in items) ...moneyRows(item['refunds'])];
  final lines = [
    'AIRway order statement #${order['id']}',
    'Order status: ${order['status']}',
    if (order['created_at'] != null) 'Placed: ${moneyDate(order['created_at'])}',
    '',
    for (final item in items) ...[
      '${item['service']?['service_title'] ?? 'Service'} × ${item['quantity']} — $currency ${item['line_total']} (${item['booking_status']})',
      if (item['appointment_group_number'] != null) 'Appointment #${item['appointment_group_number']}',
      if (paise(item['discount_amount']) > 0) '  Offer included: $currency ${item['discount_amount']}',
      if (paise(item['tax_amount']) > 0) '  Tax included: $currency ${item['tax_amount']}',
      for (final extra in moneyRows(item['extra_work']))
        if (extra['status'] == 'approved')
          '  Extra work #${extra['id']}: $currency ${extra['total_amount']} (tax ${extra['tax_amount']}, ${extra['payment_status']})',
    ],
    '',
    'Subtotal: $currency ${order['subtotal']}',
    'Discount: $currency ${order['discount_amount']}',
    for (final offer in moneyRows(order['campaigns'])) '  ${offerLine(offer)}',
    'Tax: $currency ${order['tax_amount']}',
    'Order total: $currency ${order['total_amount']}',
    if (money.isNotEmpty) ...[
      if (paise(money['approved_extra_total']) > 0) 'Additional approved work: $currency ${money['approved_extra_total']}',
      if (items.any((i) => i['booking_status'] == 'cancelled')) 'Cancelled services are excluded from dues.',
      '',
      'Payments received: $currency ${money['paid']}',
      'Wallet ${rupees(money['wallet_amount'])} · Online ${rupees(money['online_amount'])} · Cash ${rupees(money['cash_amount'])}',
      if (paise(money['wallet_held']) > 0) 'Wallet on hold: $currency ${money['wallet_held']}',
      if (paise(money['cancellation_fee']) > 0) 'Cancellation fee retained: $currency ${money['cancellation_fee']}',
      if (hasRefund(money)) refundSummary(money),
      'Net paid: $currency ${money['net_paid']}',
      'Due now: $currency ${money['due_now']}',
      'Due later: $currency ${money['due_later']}',
      if (paise(money['cash_pending']) > 0) 'Cash awaiting customer confirmation · ${rupees(money['cash_pending'])}',
      if (money['checkout_expired'] == true) paymentSummary(order),
      for (final g in moneyRows(order['appointment_groups']))
        if (paise(g['balance_due']) > 0)
          '  Appointment #${g['group_number']} balance: ${rupees(g['balance_due'])} (${g['cash_review_pending'] == true ? 'cash review' : g['ready_for_balance'] == true ? 'due now' : 'later'})',
    ],
    if (payments.isNotEmpty) ...['', 'Payment history', payments.join('\n\n')],
    if (refunds.isNotEmpty) ...[
      '', 'Refunds',
      for (final r in refunds)
        if (r.containsKey('wallet_status') || r.containsKey('gateway_status'))
          refundDetails(r)
        else
          'Refund #${r['id']}: $currency ${r['amount']} (${r['status']})',
    ],
  ];
  return lines.join('\n');
}


Future<void> showOrderStatement(BuildContext context, Map<String, dynamic> order) async {
  final statement = orderStatement(order);
  await showDialog<void>(context: context, builder: (dialog) => AlertDialog(
    title: const Text('Order statement'),
    content: SingleChildScrollView(child: SelectableText(statement)),
    actions: [
      TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Close')),
      TextButton.icon(icon: const Icon(Icons.share), label: const Text('Save or share'),
        onPressed: () async {
          final name = 'AIRway-order-${order['id']}.txt';
          final box = dialog.findRenderObject() as RenderBox?;
          try {
            await SharePlus.instance.share(ShareParams(
              files: [XFile.fromData(Uint8List.fromList(utf8.encode(statement)), mimeType: 'text/plain', name: name)],
              fileNameOverrides: [name],
              sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size,
            ));
          } catch (_) {
            if (dialog.mounted) ScaffoldMessenger.of(dialog).showSnackBar(
              const SnackBar(content: Text('Could not share the order statement. Please try again.')));
          }
        }),
    ],
  ));
}
