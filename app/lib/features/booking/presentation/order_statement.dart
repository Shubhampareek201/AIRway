import 'dart:convert';
import 'package:airway/features/payment/presentation/order_money_panel.dart';
import 'package:airway/features/payment/presentation/order_bill.dart';
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:airway/features/payment/data/customer_money.dart';
import 'package:airway/core/widgets/customer_ui.dart';
import 'package:airway/core/localization/airway_text.dart';

String orderStatement(Map<String, dynamic> order) {
  final currency = order['currency'] ?? 'INR';
  final items = moneyRows(order['items']);
  final money = moneySummary(order);
  final payments = paymentHistory(order);
  final expired = order['checkout_expired'] == true || money['checkout_expired'] == true;
  final closed = expired || order['status'] == 'cancelled' || money['cancelled'] == true;
  final refunds = order['refunds'] is List
      ? moneyRows(order['refunds'])
      : [for (final item in items) ...moneyRows(item['refunds'])];
  final lines = [
    'AIRway order statement #${order['id']}',
    'For your records only. This statement cannot be used as a GST invoice.',
    'Order status: ${order['status']?.toString().replaceAll('_', ' ') ?? 'Pending'}',
    if (order['created_at'] != null) 'Placed: ${moneyDate(order['created_at'])}',
    '',
    for (final item in items) ...[
      '${item['service']?['service_title'] ?? 'Service'} × ${item['quantity'] ?? 1} — $currency ${item['line_total']} (${item['booking_status']})',
      if (item['appointment_group_number'] != null) 'Appointment #${item['appointment_group_number']}',
      if (paise(item['discount_amount']) > 0) '  Offer included: $currency ${item['discount_amount']}',
      if (paise(item['tax_amount']) > 0)
        '  Tax included${billRate(item['tax_rate']) == null ? '' : ' (${billRate(item['tax_rate'])}%)'}: $currency ${item['tax_amount']}',
      for (final extra in moneyRows(item['extra_work']))
        if (extra['status'] == 'approved') ...[
          '  Extra work #${extra['id']}: $currency ${extra['total_amount']} (tax ${extra['tax_amount']}, ${extra['payment_status']})',
          for (final line in moneyRows(extra['line_items']))
            '    ${line['description'].toString().replaceAll(RegExp(r"[\r\n]+"), " ")} × ${line['quantity']} — $currency ${line['line_total']}',
        ],
    ],
    '',
    'Subtotal: $currency ${order['subtotal']}',
    'Discount: $currency ${order['discount_amount']}',
    for (final offer in moneyRows(order['campaigns'])) '  ${offerLine(offer)}',
    'Tax: $currency ${order['tax_amount']}',
    'Order total: $currency ${order['total_amount']}',
    if (money.isNotEmpty) ...[
      if (paise(money['approved_extra_total']) > 0) ...[
        'Additional approved work: $currency ${money['approved_extra_total']}',
        if (!closed && parsePaise(order['total_amount']) != null &&
            !items.any((i) => i['booking_status'] == 'cancelled'))
          'Total including extras: $currency ${decimalAmount(paise(order['total_amount']) + paise(money['approved_extra_total']))}',
      ],
      if (items.any((i) => i['booking_status'] == 'cancelled')) 'Cancelled services are excluded from dues.',
      '',
      'Payments received: $currency ${money['paid']}',
      'Wallet ${rupees(money['wallet_amount'])} · Online ${rupees(money['online_amount'])} · Cash ${rupees(money['cash_amount'])}',
      if (paise(money['wallet_held']) > 0) 'Wallet on hold: $currency ${money['wallet_held']}',
      if (paise(money['cancellation_fee']) > 0) 'Cancellation fee retained: $currency ${money['cancellation_fee']}',
      if (hasRefund(money)) refundSummary(money),
      'Net paid: $currency ${money['net_paid']}',
      if (paise(money['checking']) > 0) 'Payment under verification: $currency ${money['checking']}',
      if (!closed) ...[
        'Due now: $currency ${money['due_now']}',
        'Due later: $currency ${money['due_later']}',
      ],
      if (paise(money['cash_pending']) > 0) 'Cash awaiting customer confirmation · ${rupees(money['cash_pending'])}',
      if (expired)
        order['checkout_expiry_kind'] == 'payment_attempt' ? 'Payment status pending' : 'Checkout expired',
      for (final g in moneyRows(order['appointment_groups']))
        if (paise(g['balance_due']) > 0 && g['status'] != 'cancelled' && !closed)
          '  Appointment #${g['group_number']} balance: ${rupees(g['balance_due'])} (${g['cash_review_pending'] == true ? 'cash review' : g['payment_check_pending'] == true ? 'checking payment' : g['ready_for_balance'] == true ? 'due now' : 'later'})',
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
  final t = AirwayText.tr;
  final groups = moneyRows(order['appointment_groups']);
  final money = moneySummary(order);
  final closed = order['checkout_expired'] == true || money['checkout_expired'] == true ||
      order['status'] == 'cancelled' || money['cancelled'] == true;
  await showModalBottomSheet<void>(
    context: context, useSafeArea: true, isScrollControlled: true,
    backgroundColor: CustomerUi.soft, showDragHandle: true,
    builder: (dialog) => FractionallySizedBox(heightFactor: .92, child: SafeArea(top: false,
      child: Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(t('Order statement', 'ऑर्डर विवरण'), style: CustomerUi.heading),
              Text(t('For records only · No GST invoice', 'सिर्फ़ रिकॉर्ड के लिए · GST चालान नहीं'), style: CustomerUi.detail),
            ])),
            IconButton(icon: const Icon(Icons.close_rounded), tooltip: t('Close', 'बंद करें'),
                onPressed: () => Navigator.pop(dialog)),
          ]),
          Expanded(child: ListView(padding: const EdgeInsets.symmetric(vertical: 8), children: [
            Padding(padding: const EdgeInsets.only(bottom: 12),
              child: Text(['AIRway', '#${order['id']}', if (order['created_at'] != null) moneyDate(order['created_at'])].join('   ·   '),
                  style: CustomerUi.title)),
            OrderMoneyPanel(order, visits: groups.length < 2 || closed
                ? null : Padding(padding: const EdgeInsets.only(top: 10),
                    child: CustomerPanel(child: Column(children: [
                      for (final g in groups)
                        BillLine(t('Visit ${g['group_number']}', 'विज़िट ${g['group_number']}'),
                            g['status'] == 'cancelled' ? t('Cancelled', 'रद्द')
                            : g['balance_paid'] == true ? t('Paid', 'भुगतान हुआ')
                            : rupees(g['balance_due']),
                            note: g['status'] == 'cancelled' || g['balance_paid'] == true ? null
                                : g['cash_review_pending'] == true ? t('Cash review', 'नकद की पुष्टि')
                                : g['payment_check_pending'] == true ? t('Checking payment', 'भुगतान की जाँच')
                                : g['ready_for_balance'] == true ? t('Due now', 'अभी देय')
                                : t('Balance later', 'बाद में देय')),
                    ])))),
          ])),
          const SizedBox(height: 8),
          FilledButton.icon(style: CustomerUi.primary, icon: const Icon(Icons.ios_share_rounded, size: 18),
            label: Text(t('Save or share', 'सेव या शेयर करें')),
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
                if (dialog.mounted) {
                  ScaffoldMessenger.of(dialog).showSnackBar(SnackBar(content: Text(
                      t('Could not share the statement. Try again.', 'विवरण शेयर नहीं हुआ। फिर कोशिश करें।'))));
                }
              }
            }),
        ]),
      ),
    )),
  );
}
