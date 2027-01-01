import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/features/worker/presentation/worker_ui.dart';

// Use the server's decimal strings for display and threshold arithmetic. Never
// infer a balance from the current page of history or add gross holds to net pay.
int? workerPaise(Object? amount) {
  final match = RegExp(r'^(-?)(\d+)(?:\.(\d{1,2}))?$').firstMatch('$amount');
  if (match == null) return null;
  final rupees = int.tryParse(match[2]!);
  if (rupees == null) return null;
  final value = rupees * 100 + int.parse((match[3] ?? '').padRight(2, '0'));
  return match[1] == '-' ? -value : value;
}

// Exact decimal format for transfer APIs, independent of device locale.
String transferAmount(int paise) =>
    '${paise ~/ 100}.${(paise % 100).toString().padLeft(2, '0')}';

String workerMoney(int? paise) => paise == null
    ? '—'
    : NumberFormat.currency(
        locale: 'en_IN',
        symbol: '₹',
        decimalDigits: paise % 100 == 0 ? 0 : 2,
      ).format(paise / 100);

String _day(Object? value) {
  final date = DateTime.tryParse(value?.toString() ?? '');
  return date == null ? '' : DateFormat('d MMM yyyy').format(date.toLocal());
}

String earningStatus(Map<String, dynamic> row) {
  final t = AirwayText.tr;
  final kept = (workerPaise(row['cod_cash_retained_amount']) ?? 0) > 0;
  final offset = (workerPaise(row['cod_remittance_offset_amount']) ?? 0) > 0;
  return switch (row['status']) {
    'pending' => t('Estimated', 'अनुमानित'),
    'on_hold' => t('Under review', 'जाँच जारी'),
    'paid' when '${row['payout_reference']}'.startsWith('DEMO-') => t('Demo transfer', 'डेमो ट्रांसफ़र'),
    'reserved' => t('Payout requested', 'अनुरोध भेजा'),
    'available' when row['settlement_batch_id'] != null => t('Weekly payout', 'साप्ताहिक भुगतान'),
    'available' => t('Payout balance', 'भुगतान बैलेंस'),
    'paid' when workerPaise(row['net_amount']) == 0 && offset => t('Cash dues cleared', 'नकद बकाया चुकाया'),
    'paid' when workerPaise(row['net_amount']) == 0 && kept => t('Received in cash', 'नकद मिला'),
    'paid' => t('Transferred', 'खाते में मिला'),
    'recovered' => t('Refund adjustment', 'रिफ़ंड में कटौती'),
    _ => t('Checking payment', 'भुगतान की जाँच'),
  };
}

/// These amounts belong to a single service, even for a multi-service visit.
class WorkerPaySplit extends StatelessWidget {
  const WorkerPaySplit(this.row, {super.key});
  final Map<String, dynamic> row;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final kept = workerPaise(row['cod_cash_retained_amount']) ?? 0;
    final offset = workerPaise(row['cod_remittance_offset_amount']) ?? 0;
    final recovery = workerPaise(row['recovery_offset_amount']) ?? 0;
    final net = workerPaise(row['net_amount']);
    final paid = workerPaise(row['partial_paid_amount']) ?? 0;
    final left = workerPaise(row['reservation_remainder']) ?? 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final part in [
          if (kept > 0) (t('Cash kept', 'अपने पास रखा नकद'), kept),
          if (offset > 0) (t('Applied to cash dues', 'नकद बकाया चुकाया'), -offset),
          if (recovery > 0) (t('Refund adjustment', 'रिफ़ंड में कटौती'), -recovery),
          if (paid > 0) (t('Previously transferred', 'पहले भेजी गई राशि'), paid),
          if (left > 0) (t('Left in wallet', 'वॉलेट में बाकी'), left),
          if (net != 0 || (kept + offset + recovery + paid == 0))
            (earningStatus(row), net == null ? null : net - left),
        ])
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: WorkerAmounts(part.$1, workerMoney(part.$2)),
          ),
      ],
    );
  }
}

class WorkerEarningRow extends StatelessWidget {
  const WorkerEarningRow(this.row, {super.key});
  final Map<String, dynamic> row;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final pending = const {'pending', 'on_hold'}.contains(row['status']);
    final split = [
      'cod_cash_retained_amount',
      'cod_remittance_offset_amount',
      'recovery_offset_amount',
      'partial_paid_amount',
      'reservation_remainder',
    ].any((field) => (workerPaise(row[field]) ?? 0) > 0);
    final amount = workerPaise(row['payout_before_offsets'] ?? row['net_amount']);
    final label = row['status'] == 'reserved' && (workerPaise(row['reservation_remainder']) ?? 0) > 0
        ? t('Partial payout requested', 'आंशिक भुगतान का अनुरोध')
        : row['status'] == 'available' && (workerPaise(row['partial_paid_amount']) ?? 0) > 0
            ? t('Partially transferred', 'कुछ राशि भेजी गई')
            : earningStatus(row);
    final date = _day(row['created_at']);
    final reference = row['payout_reference']?.toString().trim() ?? '';
    final adjustment = workerPaise(row['adjustment_amount']) ?? 0;
    final color = pending ? WorkerLook.amber : WorkerLook.forest;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        // Expansion state must never share the parent ListView's scroll key.
        key: PageStorageKey(('earning', row['id'] ?? row['booking_id'] ?? row)),
        showTrailingIcon: false,
        shape: const Border(),
        tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        title: Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: 8,
          runSpacing: 4,
          children: [
            Text(row['service_title']?.toString() ?? t('Service', 'सेवा'), style: WorkerLook.title),
            Text(workerMoney(amount), style: WorkerLook.heading.copyWith(color: color)),
          ],
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 5),
          child: Row(
            children: [
              Icon(
                pending ? Icons.schedule_rounded : Icons.check_circle_outline_rounded,
                size: 15,
                color: color,
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text([if (date.isNotEmpty) date, label].join('  ·  '), style: WorkerLook.small),
              ),
              const Icon(Icons.expand_more_rounded, size: 18, color: WorkerLook.muted),
            ],
          ),
        ),
        children: [
          const Divider(height: 12),
          if (row['booking_id'] != null) WorkerAmounts(t('Booking', 'बुकिंग'), '#${row['booking_id']}'),
          if (adjustment != 0)
            WorkerAmounts(t('Adjustment included', 'शामिल समायोजन'), workerMoney(adjustment)),
          if (split) WorkerPaySplit(row),
          if (row['status'] == 'pending')
            WorkerInfo(
              Icons.info_outline,
              t('Added after work and payment are complete.', 'काम और भुगतान के बाद कमाई जुड़ेगी।'),
            ),
          if (row['status'] == 'on_hold')
            WorkerInfo(
              Icons.info_outline,
              t('AIRway will confirm this amount after review.', 'जाँच के बाद AIRway राशि की पुष्टि करेगा।'),
            ),
          if (row['status'] == 'paid' && row['paid_at'] != null)
            WorkerAmounts(t('Settled on', 'भुगतान की तारीख'), _day(row['paid_at'])),
          if (reference.isNotEmpty && !reference.startsWith('COD-'))
            SelectableText(
              '${t('Transfer reference', 'भुगतान रेफ़रेंस')} · $reference',
              style: WorkerLook.small,
            ),
        ],
      ),
    );
  }
}

class WorkerRewardRow extends StatelessWidget {
  const WorkerRewardRow(this.row, {super.key, this.request = false});
  final Map<String, dynamic> row;
  final bool request;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final amount = workerPaise(row['amount']);
    final debit = row['type'] == 'withdrawal';
    final label = request
        ? switch (row['status']) {
            'paid' when '${row['payout_reference']}'.startsWith('DEMO-') => t('Demo transfer', 'डेमो ट्रांसफ़र'),
            'paid' => t('Transferred', 'खाते में मिला'),
            'approved' => t('Transfer approved', 'भुगतान स्वीकृत'),
            'rejected' => t('Request declined', 'अनुरोध अस्वीकृत'),
            _ => t('Payout requested', 'भुगतान का अनुरोध भेजा'),
          }
        : switch (row['type']) {
            'withdrawal' when '${row['description']}'.startsWith('DEMO-') => t('Demo transfer', 'डेमो ट्रांसफ़र'),
            'withdrawal' => t('Payout requested', 'भुगतान का अनुरोध भेजा'),
            'refund' => t('Payout returned', 'राशि वापस मिली'),
            'referral_reward' => t('Referral reward', 'रेफ़रल रिवॉर्ड'),
            _ => t('Mission reward', 'मिशन रिवॉर्ड'),
          };
    final date = _day(row['created_at'] ?? row['requested_at']);
    final sign = request || amount == null
        ? ''
        : debit
        ? '−'
        : '+';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        spacing: 8,
        runSpacing: 4,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: WorkerLook.title),
              if (date.isNotEmpty) Text(date, style: WorkerLook.small),
            ],
          ),
          Text(
            '$sign${workerMoney(amount?.abs())}',
            style: WorkerLook.heading.copyWith(color: debit || request ? WorkerLook.ink : WorkerLook.reward),
          ),
        ],
      ),
    );
  }
}

/// The collection amount is for the appointment. It is never the worker's pay.
class WorkerCollectionCard extends StatelessWidget {
  const WorkerCollectionCard({
    super.key,
    required this.cash,
    required this.stale,
    required this.busy,
    required this.onRefresh,
    required this.onCash,
    this.fallback,
  });
  final Map<String, dynamic> cash;
  final bool stale, busy;
  final VoidCallback onRefresh, onCash;
  final String? fallback;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final amount = workerPaise(cash['amount']);
    final state = stale ? 'stale' : cash['status'];
    final settled = state == 'settled';
    final available = state == 'available' && amount != null && amount > 0;
    final declined = available && cash['declined'] == true;
    final showAmount = available || state == 'awaiting_customer' || (settled && cash['method'] == 'cash');
    final title = switch (state) {
      'settled' => switch (cash['method']) {
        'cash' => t('Cash confirmed', 'नकद की पुष्टि हुई'),
        'wallet' => t('Paid by wallet', 'वॉलेट से भुगतान हुआ'),
        'advance' => t('Covered by advance', 'अग्रिम से पूरा भुगतान हुआ'),
        'online' => t('Paid online', 'ऑनलाइन भुगतान हुआ'),
        _ => t('Payment complete', 'भुगतान पूरा हुआ'),
      },
      'stale' => t('Check payment status', 'भुगतान की स्थिति जाँचें'),
      'awaiting_customer' => t('Waiting for confirmation', 'ग्राहक की पुष्टि बाकी है'),
      'online_attempt' when cash['retry'] == true => t('Online payment failed', 'ऑनलाइन भुगतान विफल'),
      'online_attempt' => t('Checking online payment', 'ऑनलाइन भुगतान की जाँच'),
      _ when declined => t('Cash report declined', 'नकद की पुष्टि नहीं हुई'),
      _ when available => t('Appointment balance', 'अपॉइंटमेंट का बाकी भुगतान'),
      _ => t('Customer payment', 'ग्राहक का भुगतान'),
    };
    final hint = switch (state) {
      'settled' => t('Nothing more to collect.', 'अब कोई राशि नहीं लेनी है।'),
      'stale' => t('Refresh before taking any cash.', 'नकद लेने से पहले रीफ़्रेश करें।'),
      'awaiting_customer' => t(
        'Ask the customer to confirm cash in their order. Do not collect again.',
        'ग्राहक अपने ऑर्डर में नकद की पुष्टि करें। दोबारा पैसे न लें।',
      ),
      'online_attempt' => t(
        'No cash. Ask the customer to check payment in AIRway.',
        'नकद न लें। ग्राहक AIRway में भुगतान जाँचें।',
      ),
      _ when declined => t(
        'Check the amount together. Only resend if you already have the cash.',
        'साथ में राशि जाँचें। नकद मिल चुका हो तभी दोबारा पुष्टि माँगें।',
      ),
      _ when available => t(
        'For UPI, the customer pays in AIRway. For cash, confirm only after you receive it.',
        'UPI से ग्राहक AIRway में भुगतान करें। नकद मिलने के बाद ही पुष्टि माँगें।',
      ),
      _ =>
        fallback ??
            t('Check the order in AIRway. Do not collect cash.', 'AIRway में ऑर्डर जाँचें। नकद न लें।'),
    };
    final color = settled
        ? WorkerLook.green
        : available && !declined
        ? WorkerLook.forest
        : WorkerLook.amber;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: AnimatedSize(
          duration: WorkerLook.motion(context),
          alignment: Alignment.topCenter,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  WorkerIcon(
                    settled ? Icons.check_circle_outline_rounded : Icons.payments_outlined,
                    color: color,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: AnimatedSwitcher(
                      duration: WorkerLook.motion(context),
                      child: Align(
                        key: ValueKey(title),
                        alignment: Alignment.centerLeft,
                        child: Text(title, style: WorkerLook.heading.copyWith(color: color)),
                      ),
                    ),
                  ),
                  if (!settled)
                    IconButton(
                      onPressed: busy ? null : onRefresh,
                      tooltip: t('Refresh payment', 'भुगतान रीफ़्रेश करें'),
                      icon: const Icon(Icons.refresh_rounded, size: 20),
                    ),
                ],
              ),
              if (showAmount && amount != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(workerMoney(amount), style: WorkerLook.page.copyWith(fontSize: 24)),
                ),
              const SizedBox(height: 6),
              Text(hint, style: WorkerLook.small.copyWith(fontSize: 13)),
              if (available) ...[
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: busy ? null : onCash,
                  icon: const Icon(Icons.payments_outlined, size: 18),
                  label: Text(
                    declined
                        ? t('Resend cash report', 'फिर से पुष्टि माँगें')
                        : t('I received cash', 'मुझे नकद मिला'),
                    textAlign: TextAlign.center,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
