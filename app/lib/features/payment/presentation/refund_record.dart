import 'package:flutter/material.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/widgets/customer_ui.dart';
import 'package:airway/features/payment/data/customer_money.dart';

import 'order_bill.dart';

class RefundRecord extends StatelessWidget {
  final Map<String, dynamic> refund;
  final ValueChanged<Map<String, dynamic>>? onConfirm;
  final VoidCallback? onSupport;

  const RefundRecord(this.refund, {super.key, this.onConfirm, this.onSupport});

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final r = refund;
    final step = r['online_step'];
    final online = paise(r['gateway_amount']) > 0;
    final wallet = paise(r['wallet_amount']) > 0;
    if (!online || step == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: SelectableText(
          refundDetails(r),
          style: CustomerUi.detail.copyWith(color: CustomerUi.ink),
        ),
      );
    }
    final review =
        step == 'review' ||
        r['status'] == 'failed' ||
        r['gateway_status'] == 'uncertain' ||
        r['gateway_status'] == 'failed';
    final received = !review && step == 'credited' && r['customer_received_at'] != null;
    final bank = !review && (received || step == 'bank_processing');
    final estimate = refundWindow(r);
    final end = DateTime.tryParse(r['expected_credit_by']?.toString() ?? '');
    final overdue =
        !received &&
        !review &&
        end != null &&
        DateTime.now()
            .toUtc()
            .add(const Duration(hours: 5, minutes: 30))
            .isAfter(DateTime.utc(end.year, end.month, end.day + 1));
    final ref = r['gateway_refund_id']?.toString().trim() ?? '';
    final processedAt = moneyDate(r['gateway_processed_at'] ?? r['processed_at']);
    final amount = rupees(r['gateway_amount']);
    final tone = review || overdue
        ? CustomerUi.amber
        : received
        ? CustomerUi.accent
        : BillTone.refund;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(Icons.undo_rounded, size: 20, color: tone),
            const SizedBox(width: 8),
            Expanded(child: Text(t('Refund tracker', 'रिफ़ंड की स्थिति'), style: CustomerUi.heading)),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                amount,
                textAlign: TextAlign.end,
                style: CustomerUi.heading.copyWith(color: tone),
              ),
            ),
          ],
        ),
        const SizedBox(height: 3),
        Text(
          [
            t('Original payment method', 'भुगतान का मूल माध्यम'),
            if (r['booking_id'] != null) t('Booking #${r['booking_id']}', 'बुकिंग #${r['booking_id']}'),
            if (r['extra_work_id'] != null) t('Extra work', 'अतिरिक्त काम'),
          ].join(' · '),
          style: CustomerUi.detail,
        ),
        const SizedBox(height: 14),
        _Step(
          label: t('Refund initiated', 'रिफ़ंड शुरू हुआ'),
          detail: moneyDate(r['created_at']),
          done: bank,
          active: !bank && !review,
        ),
        _Step(
          label: review
              ? t('Refund under review', 'रिफ़ंड की जाँच जारी है')
              : t('Bank processing', 'बैंक की प्रक्रिया'),
          detail: review
              ? t('Contact support with the reference below.', 'नीचे दिए रेफ़रेंस से सहायता लें।')
              : bank && processedAt.isNotEmpty
              ? t('Gateway processed · $processedAt', 'गेटवे से प्रोसेस हुआ · $processedAt')
              : '',
          done: received,
          active: bank && !received,
          review: review,
        ),
        _Step(
          label: t('Amount credited', 'राशि खाते में आई'),
          detail: received
              ? t(
                  'Confirmed by you · ${moneyDate(r['customer_received_at'])}',
                  'आपने पुष्टि की · ${moneyDate(r['customer_received_at'])}',
                )
              : review
              ? ''
              : overdue
              ? t(
                  'Past the estimate. Check your account or contact support.',
                  'अनुमानित समय निकल गया है। खाता जाँचें या सहायता लें।',
                )
              : estimate.isNotEmpty
              ? t(
                  'Estimated $estimate · May vary by bank',
                  'अनुमानित $estimate · बैंक के अनुसार बदल सकता है',
                )
              : t('Awaiting confirmation', 'पुष्टि का इंतज़ार है'),
          done: received,
          last: true,
        ),
        if (wallet) ...[
          const SizedBox(height: 8),
          Text(
            [
              t('AIRway wallet', 'AIRway वॉलेट'),
              rupees(r['wallet_amount']),
              switch (r['wallet_status']) {
                'credited' => t('Credited', 'जमा हुआ'),
                'failed' || 'uncertain' => t('Under review', 'जाँच जारी है'),
                _ => t('Pending', 'लंबित'),
              },
            ].join(' · '),
            style: CustomerUi.title,
          ),
        ],
        const SizedBox(height: 10),
        SelectableText(
          ref.isNotEmpty
              ? t('Refund reference  $ref', 'रिफ़ंड रेफ़रेंस  $ref')
              : t('AIRway refund #${r['id']}', 'AIRway रिफ़ंड #${r['id']}'),
          style: CustomerUi.detail,
        ),
        if (bank && !received && r['can_confirm_receipt'] == true && onConfirm != null)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: OutlinedButton.icon(
              onPressed: () => onConfirm!(r),
              icon: const Icon(Icons.check_rounded, size: 17),
              label: Text(t('I’ve received it', 'मुझे राशि मिल गई है')),
            ),
          ),
        if ((review || overdue) && onSupport != null)
          TextButton(onPressed: onSupport, child: Text(t('Get refund help', 'रिफ़ंड में सहायता लें'))),
      ],
    );
  }
}

class _Step extends StatelessWidget {
  final String label, detail;
  final bool done, active, review, last;
  const _Step({
    required this.label,
    required this.detail,
    required this.done,
    this.active = false,
    this.review = false,
    this.last = false,
  });

  @override
  Widget build(BuildContext context) {
    final tone = done
        ? CustomerUi.accent
        : review
        ? CustomerUi.amber
        : active
        ? BillTone.refund
        : CustomerUi.sub;
    return Stack(
      children: [
        if (!last)
          Positioned(
            left: 8.5,
            top: 18,
            bottom: 0,
            child: ColoredBox(
              color: done ? CustomerUi.accent : CustomerUi.line,
              child: const SizedBox(width: 1),
            ),
          ),
        Positioned(
          left: 0,
          top: 0,
          child: AnimatedSwitcher(
            duration: CustomerUi.motion(context),
            child: Icon(
              done
                  ? Icons.check_circle_rounded
                  : review
                  ? Icons.info_outline_rounded
                  : active
                  ? Icons.timelapse_rounded
                  : Icons.radio_button_unchecked,
              key: ValueKey((done, active, review)),
              size: 18,
              color: tone,
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.only(left: 28, bottom: last ? 0 : 13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: CustomerUi.title.copyWith(color: tone)),
              if (detail.isNotEmpty) Text(detail, style: CustomerUi.detail),
            ],
          ),
        ),
      ],
    );
  }
}
