import 'package:flutter/material.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/widgets/customer_ui.dart';
import 'package:airway/features/payment/data/customer_money.dart';

/// Match colours to meaning. Each state also has a text label and an icon.
abstract final class BillTone {
  static const paid = Color(0xFF206346);
  static const now = Color(0xFF8B510E);
  static const later = Color(0xFF305C82);
  static const refund = Color(0xFF66538C);
}

String _amount(int value) => '₹${decimalAmount(value)}';

String? billRate(dynamic value) {
  final rate = value?.toString().trim();
  if (rate == null || !RegExp(r'^\d+(\.\d+)?$').hasMatch(rate)) return null;
  return rate.contains('.') ? rate.replaceFirst(RegExp(r'\.?0+$'), '') : rate;
}

String _methodSummary(Map<String, dynamic> m) {
  final t = AirwayText.tr;
  return [
    if (paise(m['online_amount']) > 0) t('Online', 'ऑनलाइन'),
    if (paise(m['wallet_amount']) > 0) t('Wallet', 'वॉलेट'),
    if (paise(m['cash_amount']) > 0) t('Cash', 'नकद'),
  ].join(' + ');
}

String billRefund(Map<String, dynamic> money, {bool firstOnly = false}) {
  final t = AirwayText.tr;
  final labels = {
    'refund_review': t('Refund under review', 'रिफ़ंड की समीक्षा'),
    'refund_pending': t('Refund pending', 'रिफ़ंड बाकी'),
    'reversal_review': t('Reversal under review', 'वापसी की समीक्षा'),
    'reversal_pending': t('Reversal pending', 'वापसी बाकी'),
    'refunded': t('Refund processed', 'रिफ़ंड प्रोसेस हुआ'),
    'reversed': t('Reversed', 'वापसी हुई'),
  };
  final entries = [
    for (final entry in labels.entries)
      if (paise(money[entry.key]) > 0) '${entry.value} · ${rupees(money[entry.key])}',
  ];
  return firstOnly ? entries.firstOrNull ?? '' : entries.join('\n');
}

/// A receipt row keeps figures aligned and stacks at larger accessibility sizes.
class BillLine extends StatelessWidget {
  const BillLine(this.label, this.value, {super.key, this.tone, this.strong = false, this.note, this.icon});
  final String label;
  final String value;
  final String? note;
  final Color? tone;
  final IconData? icon;
  final bool strong;

  @override
  Widget build(BuildContext context) {
    final labelWidget = Row(
      children: [
        if (icon != null) ...[Icon(icon, size: 17, color: tone ?? CustomerUi.sub), const SizedBox(width: 8)],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: (strong ? CustomerUi.title : CustomerUi.detail).copyWith(
                  color: tone ?? (strong ? CustomerUi.ink : CustomerUi.sub),
                ),
              ),
              if (note?.isNotEmpty == true) Text(note!, style: CustomerUi.detail.copyWith(fontSize: 11.5)),
            ],
          ),
        ),
      ],
    );
    final style = CustomerUi.title.copyWith(
      color: tone ?? CustomerUi.ink,
      fontSize: strong ? 16 : 13,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final amount = Text(value, textAlign: TextAlign.end, style: style);
    return Semantics(
      container: true,
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: strong ? 7 : 5),
        child: LayoutBuilder(
          builder: (context, c) {
            final scale = MediaQuery.textScalerOf(context).scale(style.fontSize!);
            if (c.maxWidth < 132 + scale * (value.length * .64 + 1)) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [labelWidget, const SizedBox(height: 3), amount],
              );
            }
            return Row(
              children: [
                Expanded(child: labelWidget),
                const SizedBox(width: 9),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: c.maxWidth * .54),
                  child: amount,
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Payment timing comes from the order ledger, including split visits and holds.
/// Never derive a new 30/70 split from a rounded total.
class BookingAmounts extends StatelessWidget {
  const BookingAmounts(this.order, {super.key, this.onBill});
  final Map<String, dynamic> order;
  final VoidCallback? onBill;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final m = moneySummary(order);
    final cancelled = m['cancelled'] == true || order['status'] == 'cancelled';
    final expired = order['checkout_expired'] == true || m['checkout_expired'] == true;
    final closed = expired || cancelled;
    final paid = paise(m['paid']);
    final now = closed ? 0 : paise(m['due_now']);
    final later = closed ? 0 : paise(m['due_later']);
    final advance = order['ready_for_advance'] == true;
    final inspection = moneyRows(order['items'])
        .any((r) => r['booking_mode'] == 'inspection' && r['booking_status'] != 'cancelled');
    final method = _methodSummary(m);
    final ready = moneyRows(order['appointment_groups']).where((g) => g['ready_for_balance'] == true);
    final cash = order['cash_available'] == true || ready.any((g) => g['cash_available'] == true);
    final extra = paise(m['separate_extra_due']) > 0;
    final hasBalance = paise(m['balance_payable_now']) > 0;
    final when = inspection
        ? t('After estimate approval or completion', 'अनुमान मंज़ूर होने या काम पूरा होने पर')
        : t('After the completion OTP for each visit', 'हर विज़िट का काम पूरा होने के OTP के बाद');
    final dueLabel = advance
        ? t('Advance due now', 'अभी अग्रिम दें')
        : !hasBalance && extra
        ? t('Extra work due now', 'अभी अतिरिक्त काम का भुगतान')
        : t('Pay now', 'अभी दें');
    final methods = advance || !hasBalance
        ? t('Online only', 'सिर्फ़ ऑनलाइन')
        : extra || ready.length > 1
        ? t('See payment options by visit', 'हर विज़िट के भुगतान विकल्प देखें')
        : cash
        ? t('Online, wallet or cash', 'ऑनलाइन, वॉलेट या नकद')
        : t('Online or wallet', 'ऑनलाइन या वॉलेट');
    return CustomerPanel(
      onTap: onBill,
      padding: const EdgeInsets.fromLTRB(15, 12, 15, 11),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            runSpacing: 4,
            spacing: 6,
            children: [
              Text(t('Payment', 'भुगतान'), style: CustomerUi.heading),
              if (onBill != null) Text(t('View bill  ›', 'बिल देखें  ›'), style: CustomerUi.action),
            ],
          ),
          const Divider(color: CustomerUi.line, height: 18),
          if (paid > 0)
            BillLine(
              !closed && m['fully_paid'] == true && !hasRefund(m)
                  ? t('Paid in full', 'पूरा भुगतान हुआ')
                  : t('Paid', 'भुगतान हुआ'),
              _amount(paid),
              tone: BillTone.paid,
              strong: now == 0,
              icon: Icons.check_circle_outline_rounded,
              note: method,
            ),
          if (paise(m['checking']) > 0)
            BillLine(
              t('Under verification', 'जाँच जारी है'),
              rupees(m['checking']),
              icon: Icons.hourglass_top_rounded,
              tone: BillTone.now,
              note: t('Wait before paying again', 'दोबारा भुगतान से पहले इंतज़ार करें'),
            ),
          if (paise(m['cash_pending']) > 0)
            BillLine(
              t('Confirm cash', 'नकद की पुष्टि करें'),
              rupees(m['cash_pending']),
              icon: Icons.payments_outlined,
              tone: BillTone.now,
            ),
          if (now > 0)
            BillLine(
              dueLabel,
              _amount(now),
              tone: BillTone.now,
              strong: true,
              icon: Icons.account_balance_wallet_outlined,
              note: methods,
            ),
          if (later > 0)
            BillLine(
              t('Pay later', 'बाद में दें'),
              _amount(later),
              tone: BillTone.later,
              icon: Icons.schedule_rounded,
              note: when,
            ),
          if (hasRefund(m))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Text(billRefund(m), style: CustomerUi.action.copyWith(color: BillTone.refund)),
            ),
          if (paid == 0 &&
              now == 0 &&
              later == 0 &&
              !hasRefund(m) &&
              paise(m['checking']) == 0 &&
              paise(m['cash_pending']) == 0)
            Text(
              closed ? t('Nothing to pay', 'कोई भुगतान बाकी नहीं') : paymentSummary(order),
              style: CustomerUi.title,
            ),
        ],
      ),
    );
  }
}

class OrderBill extends StatelessWidget {
  const OrderBill(this.order, {super.key});
  final Map<String, dynamic> order;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final items = moneyRows(order['items']);
    final m = moneySummary(order);
    final partial =
        order['status'] == 'partially_cancelled' ||
        order['status'] == 'cancelled' ||
        items.any((row) => row['booking_status'] == 'cancelled');
    final extras = <Map<String, dynamic>>[
      for (final row in items)
        if (row['booking_status'] != 'cancelled')
          ...moneyRows(row['extra_work']).where((e) => e['status'] == 'approved'),
    ];
    final discounts = moneyRows(order['campaigns'])
        .map((row) => row['name'])
        .whereType<String>()
        .where((s) => s.isNotEmpty)
        .join(' · ');
    final extraTotal = paise(m['approved_extra_total']);
    final subtotal = parsePaise(order['subtotal']);
    final discount = paise(order['discount_amount']);
    final tax = parsePaise(order['tax_amount']);
    final total = parsePaise(order['total_amount']);
    final rates = items.map((row) => billRate(row['tax_rate'])).toSet();
    final rate = rates.length == 1 ? rates.first : null;
    final taxTitle = rate == null ? t('Tax', 'कर') : t('Tax ($rate%)', 'कर ($rate%)');
    final mixedTax = rate == null && items.any((row) => paise(row['tax_amount']) > 0);
    final hasLines =
        items.isNotEmpty &&
        items.every((row) => parsePaise(row['line_subtotal']) != null) &&
        items.fold<int>(0, (sum, row) => sum + paise(row['line_subtotal'])) == subtotal;
    return CustomerPanel(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.receipt_long_outlined, size: 19, color: CustomerUi.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  partial ? t('Original bill', 'मूल बिल') : t('Bill details', 'बिल का विवरण'),
                  style: CustomerUi.heading,
                ),
              ),
              Text('#${order['id']}', style: CustomerUi.detail),
            ],
          ),
          const SizedBox(height: 9),
          if (hasLines)
            for (final item in items)
              BillLine(
                _itemName(item),
                rupees(item['line_subtotal']),
                note: [
                  if (item['booking_status'] == 'cancelled') t('Cancelled', 'रद्द'),
                  if (item['service']?['variant_title']?.toString().isNotEmpty == true)
                    item['service']['variant_title'].toString(),
                ].join(' · '),
              )
          else if (items.isNotEmpty)
            Text(items.map(_itemName).join(' · '), style: CustomerUi.detail),
          if (!hasLines || items.length > 1) ...[
            if (hasLines) const Divider(height: 12, color: CustomerUi.line),
            if (subtotal != null) BillLine(t('Service subtotal', 'सेवाओं का कुल'), _amount(subtotal)),
          ],
          if (discount > 0)
            BillLine(
              t('Offer savings', 'ऑफ़र की बचत'),
              '−${_amount(discount)}',
              tone: BillTone.paid,
              note: discounts,
            ),
          if (discount > 0 && subtotal != null && subtotal >= discount)
            BillLine(t('After discount', 'छूट के बाद'), _amount(subtotal - discount)),
          if (tax != null)
            BillLine(taxTitle, _amount(tax), note: tax == 0 ? t('No tax charged', 'कोई कर नहीं') : null),
          if (mixedTax)
            _BillFold(t('Tax by service', 'सेवा के अनुसार कर'), [
              for (final row in items)
                if (row['tax_amount'] != null)
                  BillLine(
                    _itemName(row),
                    rupees(row['tax_amount']),
                    note: billRate(row['tax_rate']) == null ? null : '${billRate(row['tax_rate'])}%',
                  ),
            ]),
          const Divider(height: 14, color: CustomerUi.line),
          if (total != null)
            BillLine(
              partial ? t('Original total', 'मूल कुल') : t('Order total', 'ऑर्डर का कुल'),
              _amount(total),
              strong: true,
            ),
          if (extraTotal > 0) ...[
            BillLine(t('Approved extra work', 'मंज़ूर अतिरिक्त काम'), _amount(extraTotal)),
            if (extras.isNotEmpty)
              _BillFold(t('Extra charges & tax', 'अतिरिक्त शुल्क और कर'), [
                for (final e in extras)
                  BillLine(
                    t('Work #${e['id']}', 'काम #${e['id']}'),
                    rupees(e['total_amount']),
                    note: e['tax_amount'] == null
                        ? null
                        : t('Includes ${rupees(e['tax_amount'])} tax', 'कर ${rupees(e['tax_amount'])} शामिल'),
                  ),
              ]),
            if (!partial && total != null)
              BillLine(
                t('Total including extras', 'अतिरिक्त काम सहित कुल'),
                _amount(total + extraTotal),
                strong: true,
              ),
          ],
          if (partial)
            Text(
              t(
                'Cancelled services are excluded from the amount due. Refunds are listed separately.',
                'देय राशि में रद्द सेवाएँ शामिल नहीं हैं। रिफ़ंड अलग दिखाए गए हैं।',
              ),
              style: CustomerUi.detail,
            ),
        ],
      ),
    );
  }

  String _itemName(Map<String, dynamic> item) {
    final name =
        item['service']?['service_title'] ?? item['service_title'] ?? AirwayText.tr('Service', 'सेवा');
    final count = int.tryParse('${item['quantity']}') ?? 1;
    return count > 1 ? '$name × $count' : name.toString();
  }
}

class _BillFold extends StatelessWidget {
  const _BillFold(this.label, this.children);
  final String label;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    dense: true,
    shape: const Border(),
    collapsedShape: const Border(),
    title: Text(label, style: CustomerUi.action),
    children: children,
  );
}
