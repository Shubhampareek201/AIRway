import 'dart:math' as math;
import 'order_bill.dart';

import 'package:flutter/material.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/features/payment/data/customer_money.dart';
import 'package:airway/features/wallet/wallet_policy.dart';
import 'package:airway/core/widgets/customer_ui.dart';

const _green = AirwayColors.primary;
const _muted = AirwayColors.textSecondary;
const _detail = TextStyle(color: _muted, height: 1.5, fontSize: 12);

class _Line extends StatelessWidget {
  final String label;
  final String value;
  const _Line(this.label, this.value);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(children: [
      Expanded(child: Text(label, style: _detail)),
      const SizedBox(width: 8),
      Flexible(child: Text(value, textAlign: TextAlign.end,
          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13))),
    ]),
  );
}

class RefundRecord extends StatelessWidget {
  final Map<String, dynamic> refund;
  const RefundRecord(this.refund, {super.key});

  @override
  Widget build(BuildContext context) {
    final lines = refundDetails(refund).split('\n');
    return Padding(padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.undo_rounded, color: _green, size: 17),
          const SizedBox(width: 7),
          Expanded(child: SelectableText(lines.first, style: CustomerUi.title)),
        ]),
        if (lines.length > 1) ...[
          const SizedBox(height: 6),
          SelectableText(lines.skip(1).join('\n'), style: _detail.copyWith(color: CustomerUi.ink)),
        ],
      ]),
    );
  }
}

class CashReviewCard extends StatelessWidget {
  final Map<String, dynamic> receipt;
  final bool busy;
  final ValueChanged<bool> onDecision;
  const CashReviewCard({super.key, required this.receipt, required this.busy, required this.onDecision});

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final amount = rupees(receipt['amount']);
    final group = receipt['group_number'];
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AirwayColors.cream, borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AirwayColors.borderStrong),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Icon(Icons.payments_outlined, color: _green, size: 20),
          const SizedBox(width: 8),
          Expanded(child: Text(t('Did you pay $amount in cash?', 'क्या आपने $amount नकद दिए?'),
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16))),
        ]),
        const SizedBox(height: 6),
        Text([
          if (group != null) t('Appointment $group', 'अपॉइंटमेंट $group'),
          moneyDate(receipt['reported_at']),
        ].join(' · '), style: _detail),
        const SizedBox(height: 6),
        Text(t('Your professional reported this amount. Confirm only if it matches what you handed over.',
            'प्रोफ़ेशनल ने यह राशि दर्ज की है। आपने इतने ही नकद दिए हों तभी पुष्टि करें।'),
            style: _detail.copyWith(color: AirwayColors.ink)),
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 4, children: [
          FilledButton(onPressed: busy ? null : () => onDecision(true),
              child: Text(t('Yes, I paid', 'हाँ, मैंने दिए'))),
          OutlinedButton(onPressed: busy ? null : () => onDecision(false),
              child: Text(t('No or incorrect', 'नहीं या राशि गलत है'))),
        ]),
      ]),
    );
  }
}

class OrderMoneyPanel extends StatelessWidget {
  final Map<String, dynamic> order;
  final VoidCallback? onStatement;
  final Widget? visits;
  const OrderMoneyPanel(this.order, {super.key, this.onStatement, this.visits});

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final m = moneySummary(order);
    final activity = paymentHistory(order);
    final refunds = order['refunds'] is List ? moneyRows(order['refunds'])
        : [for (final row in moneyRows(order['items'])) ...moneyRows(row['refunds'])];
    final split = ['online_amount', 'cash_amount', 'wallet_amount']
        .where((key) => paise(m[key]) > 0).length > 1;
    final held = paise(m['wallet_held']) > 0;
    final fee = paise(m['cancellation_fee']) > 0;
    final net = paise(m['refunded']) > 0 && m['net_paid'] != null;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      BookingAmounts(order),
      if (visits != null) visits!,
      const SizedBox(height: 12),
      OrderBill(order),
      if (split || held || fee || net || refunds.isNotEmpty || activity.isNotEmpty) ...[
        const SizedBox(height: 12),
        CustomerPanel(padding: const EdgeInsets.fromLTRB(15, 10, 15, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (split) ...[
              Text(t('How you paid', 'भुगतान के तरीके'), style: CustomerUi.title),
              const SizedBox(height: 5),
              if (paise(m['online_amount']) > 0)
                BillLine(t('Online', 'ऑनलाइन'), rupees(m['online_amount']), icon: Icons.credit_card_rounded),
              if (paise(m['cash_amount']) > 0)
                BillLine(t('Cash', 'नकद'), rupees(m['cash_amount']), icon: Icons.payments_outlined),
              if (paise(m['wallet_amount']) > 0)
                BillLine(t('AIRway wallet', 'AIRway वॉलेट'), rupees(m['wallet_amount']), icon: Icons.wallet_outlined),
            ],
            if (held) BillLine(t('Wallet on hold', 'वॉलेट में रोकी गई राशि'), rupees(m['wallet_held']), tone: BillTone.now),
            if (fee) BillLine(t('Cancellation fee retained', 'रद्द करने का शुल्क'), rupees(m['cancellation_fee'])),
            if (net)
              BillLine(t('Net paid after refunds', 'रिफ़ंड के बाद भुगतान'), rupees(m['net_paid']), strong: true),
            if (refunds.isNotEmpty)
              _History(t('Refund details', 'रिफ़ंड का विवरण'), [for (final r in refunds) RefundRecord(r)]),
            if (activity.isNotEmpty)
              _History(t('Payment history', 'भुगतान इतिहास'), [
                for (final line in activity) Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: SelectableText(line, style: _detail.copyWith(color: AirwayColors.ink)),
                ),
              ]),
          ])),
      ],
      if (onStatement != null) ...[
        const SizedBox(height: 10),
        OutlinedButton.icon(onPressed: onStatement, icon: const Icon(Icons.receipt_long_outlined, size: 17),
            label: Text(t('Order statement', 'ऑर्डर विवरण'))),
      ],
    ]);
  }
}

class _History extends StatelessWidget {
  final String title;
  final List<Widget> records;
  const _History(this.title, this.records);

  @override
  Widget build(BuildContext context) => ExpansionTile(
    key: ValueKey(title),
    tilePadding: EdgeInsets.zero, expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
    shape: const Border(), collapsedShape: const Border(),
    title: Text('$title (${records.length})', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
    children: [
      for (var index = 0; index < records.length; index++) ...[
        if (index > 0) const Divider(height: 6),
        records[index],
      ],
    ],
  );
}

Future<int?> reviewPayment(BuildContext context, {
  required String stage, required String title, required int due, required int? available,
  required Map<String, dynamic>? pending, bool cashAvailable = false, int? later,
}) => showModalBottomSheet<int>(
  context: context, isScrollControlled: true, useSafeArea: true, showDragHandle: true,
  builder: (_) => _Review(stage: stage, title: title, due: due, available: available, pending: pending,
      cashAvailable: cashAvailable, later: later),
);

class _Review extends StatefulWidget {
  final String stage;
  final String title;
  final int due;
  final int? available;
  final Map<String, dynamic>? pending;
  final bool cashAvailable;
  final int? later;
  const _Review({required this.cashAvailable, required this.later, required this.stage, required this.title, required this.due, required this.available, required this.pending});

  @override
  State<_Review> createState() => _ReviewState();
}

class _ReviewState extends State<_Review> {
  final controller = TextEditingController();
  bool showCash = false;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final pending = widget.pending;
    final cash = widget.cashAvailable && widget.stage == 'balance' && pending == null;
    final total = '₹${decimalAmount(widget.due)}';
    final eligible = WalletPolicy.allows(widget.stage);
    final limit = eligible ? math.min(widget.due, widget.available ?? 0) : 0;
    final input = controller.text.trim();
    final previousSplit = !eligible && paise(pending?['wallet_amount']) > 0;
    final wallet = !eligible ? 0 : pending != null ? parsePaise(pending['wallet_amount']) :
        input.isEmpty ? 0 : parsePaise(input);
    final changed = pending != null && paise(pending['amount']) != widget.due;
    final valid = !previousSplit && !changed && wallet != null && wallet <= widget.due &&
        (pending != null || wallet <= limit);
    final applied = wallet ?? 0;
    final online = widget.due - applied;
    return SafeArea(top: false, child: SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(22, 0, 22, 18 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(widget.title, style: CustomerUi.heading),
        const SizedBox(height: 12),
        CustomerPanel(color: CustomerUi.wash,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(AirwayText.tr('Payment total', 'कुल भुगतान'), style: CustomerUi.detail),
            const SizedBox(height: 5),
            Text('₹${decimalAmount(widget.due)}', style: CustomerUi.page.copyWith(color: _green)),
          ])),
        const SizedBox(height: 14),
        if (cash) ...[
          SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(value: false, label: Text(t('Online / wallet', 'ऑनलाइन / वॉलेट'))),
              ButtonSegment(value: true, label: Text(t('Pay in cash', 'नकद भुगतान'))),
            ],
            selected: {showCash},
            onSelectionChanged: (value) {
              FocusScope.of(context).unfocus();
              setState(() => showCash = value.single);
            },
          ),
          const SizedBox(height: 14),
        ],
        if (cash && showCash) ...[
          Text(t('Pay $total to your professional', 'प्रोफ़ेशनल को $total नकद दें'), style: CustomerUi.heading),
          const SizedBox(height: 8),
          Text(t('Ask them to record it in AIRway while you are together. Confirm the cash request only after you have handed over this exact amount.',
              'प्रोफ़ेशनल से आपके सामने AIRway में नकद दर्ज करने को कहें। सही राशि देने के बाद ही उसकी पुष्टि करें।'), style: _detail),
          const SizedBox(height: 8),
          Text(t('Cash covers the full balance. Your wallet stays unchanged. Do not pay online as well.',
              'पूरी शेष राशि नकद दें। वॉलेट से पैसे नहीं कटेंगे। ऑनलाइन दोबारा भुगतान न करें।'),
              style: CustomerUi.action.copyWith(color: BillTone.now)),
          const SizedBox(height: 18),
          FilledButton(style: CustomerUi.primary, onPressed: () => Navigator.pop(context),
              child: Text(t('Back to booking', 'बुकिंग पर लौटें'))),
        ] else ...[
        if (widget.stage == 'advance' && (widget.later ?? 0) > 0)
          BillLine(t('Remaining after advance', 'अग्रिम के बाद बाकी'), '₹${decimalAmount(widget.later!)}',
              tone: BillTone.later),
        if (!eligible)
          Text(widget.stage == 'advance' ? WalletPolicy.advance : WalletPolicy.onlineOnly,
              style: _detail.copyWith(color: _green, fontWeight: FontWeight.w600)),
        if (pending != null) ...[
          if (!eligible) const SizedBox(height: 8),
          Text(previousSplit
              ? 'An earlier wallet payment is pending. Check its status before paying again. Contact support if it stays pending.'
              : changed
                  ? 'The amount has changed while a payment is pending. Refresh or contact support before continuing.'
                  : 'Payment #${pending['id']} is awaiting confirmation. Continue only if you were not debited.',
              style: _detail),
          if (paise(pending['wallet_held']) > 0) _Line('Wallet on hold', rupees(pending['wallet_held'])),
        ] else if (eligible && widget.available == null)
          const Text('Wallet unavailable. Continue online or reopen to check your balance.', style: _detail)
        else if (eligible) ...[
          _Line(AirwayText.tr('Available wallet balance', 'उपलब्ध वॉलेट बैलेंस'), '₹${decimalAmount(widget.available!)}'),
          if (limit > 0) ...[
            Text(AirwayText.tr('Choose how much to use. Any unused funds stay in your wallet.',
                'जितना इस्तेमाल करना है उतना चुनें। बचे हुए पैसे वॉलेट में रहेंगे।'), style: _detail),
            const SizedBox(height: 10),
            TextField(
              controller: controller, keyboardType: const TextInputType.numberWithOptions(decimal: true),
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: AirwayText.tr('Use wallet', 'वॉलेट से भुगतान'), prefixText: '₹ ', hintText: '0.00',
                filled: true, fillColor: CustomerUi.soft,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                errorText: valid ? null : 'Enter up to ₹${decimalAmount(limit)} with at most 2 decimals.',
                errorMaxLines: 2,
                suffixIcon: TextButton(onPressed: () => setState(() {
                  controller.text = wallet == limit ? '' : decimalAmount(limit);
                }), child: Text(wallet == limit ? 'Clear' : 'Use max')),
              ),
            ),
          ],
        ],
        const SizedBox(height: 12),
        AnimatedSize(duration: CustomerUi.motion(context), curve: Curves.easeOutCubic,
          child: valid ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (eligible) ...[
              _Line(AirwayText.tr('From AIRway wallet', 'AIRway वॉलेट से'), '₹${decimalAmount(applied)}'),
              if (widget.due > 0)
                Padding(padding: const EdgeInsets.symmetric(vertical: 8),
                  child: TweenAnimationBuilder<double>(
                    duration: CustomerUi.motion(context), curve: Curves.easeOutCubic,
                    tween: Tween<double>(begin: 0, end: applied / widget.due),
                    builder: (_, ratio, _) => LinearProgressIndicator(
                      value: ratio, color: _green, minHeight: 6, backgroundColor: CustomerUi.line,
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
            ],
            _Line(AirwayText.tr('Online payment', 'ऑनलाइन भुगतान'), '₹${decimalAmount(online)}'),
          ]) : const SizedBox.shrink(),
        ),
        const SizedBox(height: 14),
        FilledButton(
          style: CustomerUi.primary,
          onPressed: valid ? () => Navigator.pop(context, wallet) : null,
          child: Text(!valid ? 'Review amount' : online == 0
              ? 'Pay ₹${decimalAmount(widget.due)} from wallet'
              : 'Continue online · ₹${decimalAmount(online)}'),
        ),
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t('Back to booking', 'बुकिंग पर लौटें'))),
        ],
      ]),
    ));
  }
}
