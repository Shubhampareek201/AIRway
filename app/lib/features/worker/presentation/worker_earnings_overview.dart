import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/features/worker/presentation/worker_ui.dart';
import 'package:airway/features/worker/presentation/widgets/worker_payout_account.dart';
import 'package:airway/features/worker/presentation/worker_money.dart';

class JobPayout {
  JobPayout(Map<String, dynamic> summary, Map<String, dynamic> withdrawal)
      : available = workerPaise(summary['available']),
        pending = workerPaise(summary['pending']) ?? 0,
        held = workerPaise(summary['on_hold']) ?? 0,
        unpriced = int.tryParse('${summary['unpriced']}') ?? 0,
        weekly = workerPaise(summary['weekly']) ?? 0,
        bankPaid = workerPaise(summary['bank_paid']),
        cashKept = workerPaise(summary['cash_kept']) ?? 0,
        reason = withdrawal['lock_reason']?.toString() ?? '',
        reserved = workerPaise(summary['reserved']) ?? 0,
        earned = workerPaise(summary['earned']),
        paid = workerPaise(summary['paid']),
        cashDue = workerPaise(summary['cod_remittance_due']) ?? 0,
        adjusted = workerPaise(summary['cod_remittance_adjusted']) ?? 0,
        remitted = workerPaise(summary['cod_cash_remitted']) ?? 0,
        minimum = workerPaise(withdrawal['minimum_amount']),
        latest = withdrawal['latest_request'] is Map
            ? Map<String, dynamic>.from(withdrawal['latest_request'] as Map) : null,
        _locked = withdrawal['locked'] == true,
        _eligible = withdrawal['can_request'] == true;

  final int? available, minimum, earned, paid, bankPaid;
  final int unpriced, weekly, cashKept;
  final String reason;
  final int pending, held, reserved, cashDue, adjusted, remitted;
  final Map<String, dynamic>? latest;
  final bool _locked, _eligible;

  bool get requested => reserved > 0 || latest?['status'] == 'pending';
  bool get canRequest => _eligible && reason.isEmpty && !_locked && !requested && cashDue == 0 &&
      minimum != null && (available ?? 0) > 0 && available! >= minimum!;
  String get balance => workerMoney(available);

  String get expectedAmount {
    final cents = available!;
    return '${cents ~/ 100}.${(cents % 100).toString().padLeft(2, '0')}';
  }

  bool get hasHolds => held > 0 || unpriced > 0;
}

class WorkerEarningsTabs extends StatelessWidget {
  const WorkerEarningsTabs({super.key, required this.selected, required this.onChange});
  final int selected;
  final ValueChanged<int> onChange;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final labels = [t('Overview', 'सारांश'), t('History', 'इतिहास'), t('Rewards', 'रिवॉर्ड')];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: LayoutBuilder(builder: (context, bounds) {
        if (bounds.maxWidth < 260 || MediaQuery.textScalerOf(context).scale(13) > 17) {
          return WorkerFilters(labels: labels, selected: selected, onChange: onChange);
        }
        return Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(color: WorkerLook.line, borderRadius: BorderRadius.circular(15)),
          child: Stack(children: [
            Positioned.fill(child: AnimatedAlign(
              alignment: AlignmentDirectional(selected - 1.0, 0),
              duration: WorkerLook.motion(context, 230), curve: Curves.easeOutCubic,
              child: FractionallySizedBox(widthFactor: 1 / labels.length, heightFactor: 1,
                child: DecoratedBox(decoration: BoxDecoration(
                  color: Colors.white, borderRadius: BorderRadius.circular(12),
                  boxShadow: const [BoxShadow(color: Color(0x12214735), blurRadius: 5, offset: Offset(0, 2))],
                )),
              ),
            )),
            Row(children: [
              for (var i = 0; i < labels.length; i++)
                Expanded(child: Semantics(selected: selected == i, button: true, child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12), onTap: () => onChange(i),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 42),
                      child: Center(child: AnimatedDefaultTextStyle(
                        duration: WorkerLook.motion(context),
                        style: WorkerLook.title.copyWith(fontSize: 12.5,
                            color: i == selected ? WorkerLook.forest : WorkerLook.muted),
                        child: Text(labels[i], textAlign: TextAlign.center),
                      )),
                    ),
                  ),
                ))),
            ]),
          ]),
        );
      }),
    );
  }
}

class WorkerEarningsOverview extends StatelessWidget {
  const WorkerEarningsOverview({
    super.key, required this.payout, required this.account, required this.busy,
    required this.onRequest, required this.onHistory, required this.onRetry,
  });

  final JobPayout payout;
  final WorkerPayoutAccount account;
  final bool busy;
  final VoidCallback onRequest;
  final ValueChanged<String?> onHistory;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final p = payout;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _BalanceCard(payout: p, onRequest: onRequest, busy: busy, onRetry: onRetry),
      const SizedBox(height: 12),
      if (p.latest != null || p.reserved > 0) ...[
        const SizedBox(height: 12),
        _LatestRequest(payout: p),
      ],
      if (p.weekly > 0) ...[
        const SizedBox(height: 10),
        Card(margin: EdgeInsets.zero, child: _AmountRow(
          title: t('Weekly payout', 'साप्ताहिक भुगतान'), amount: workerMoney(p.weekly),
          detail: t('Already scheduled', 'भुगतान तय है'), icon: Icons.event_available_rounded,
          onTap: () => onHistory('weekly'),
        )),
      ],
      const SizedBox(height: 12),
      account,
      if (p.pending > 0 || p.hasHolds) ...[
        const SizedBox(height: 22),
        Text(t('Not yet available', 'अभी उपलब्ध नहीं'), style: WorkerLook.heading),
        const SizedBox(height: 9),
        Card(margin: EdgeInsets.zero, clipBehavior: Clip.antiAlias, child: Column(children: [
          if (p.pending > 0)
            _AmountRow(
              icon: Icons.schedule_rounded, title: t('Estimated earnings', 'अनुमानित कमाई'),
              amount: workerMoney(p.pending), onTap: () => onHistory('pending'),
              detail: t('After completion and payment', 'काम और भुगतान के बाद'),
            ),
          if (p.pending > 0 && p.hasHolds) const Divider(height: 1, indent: 58),
          if (p.hasHolds)
            _AmountRow(
              icon: Icons.pause_circle_outline_rounded, title: t('On hold', 'रोक लगी है'),
              amount: p.held > 0 ? workerMoney(p.held) : '—', onTap: () => onHistory('on_hold'),
              detail: p.unpriced > 0
                  ? t('Amount pending for ${p.unpriced} job(s)', '${p.unpriced} काम की राशि अभी तय नहीं है')
                  : t('Under review by AIRway', 'AIRway जाँच कर रहा है'),
            ),
        ])),
      ],
      const SizedBox(height: 20),
      _LifetimeDetails(payout: p, onHistory: () => onHistory(null)),
    ]);
  }
}

class _BalanceCard extends StatelessWidget {
  const _BalanceCard({required this.payout, required this.busy, required this.onRequest, required this.onRetry});

  final JobPayout payout;
  final bool busy;
  final VoidCallback onRequest;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final p = payout;
    final t = AirwayText.tr;
    final available = p.available ?? 0;
    final target = p.minimum ?? 0;
    final locked = p._locked || p.requested || p.cashDue > 0;
    final progress = !locked && !p.canRequest && p.available != null &&
        target > 0 && available >= 0 && available < target;
    final status = p.available == null
        ? t('Balance unavailable. Refresh to try again.', 'राशि नहीं दिख रही। रीफ़्रेश करें।')
        : p.reason == 'finance_review'
            ? t('Payouts paused for refund review.', 'रिफ़ंड की जाँच तक भुगतान रुका है।')
        : p.reason == 'approval'
            ? t('Your profile needs approval.', 'आपकी प्रोफ़ाइल की मंज़ूरी बाकी है।')
        : p.cashDue > 0
            ? t('${workerMoney(p.cashDue)} cash due to AIRway. Eligible earnings will clear this before payouts resume.',
                'AIRway का ${workerMoney(p.cashDue)} नकद बकाया है। अगली योग्य कमाई से बकाया कटने तक निकासी रुकी है।')
        : p.requested
            ? t('Your pending payout is separate from this balance.',
                'अनुरोध की गई राशि इस बैलेंस से अलग है।')
        : p._locked
            ? t('Payouts are paused until AIRway reopens withdrawals.',
                'AIRway की ओर से निकासी दोबारा खुलने तक भुगतान रुका है।')
        : progress
            ? t('${workerMoney(target - available)} more to reach the ${workerMoney(target)} minimum',
                '${workerMoney(target)} की न्यूनतम राशि के लिए ${workerMoney(target - available)} और चाहिए')
        : p.reason == 'bank_required'
            ? t('Confirm your bank account below.', 'नीचे अपने बैंक खाते की पुष्टि करें।')
        : !p.canRequest
            ? t('Payouts are currently unavailable.', 'अभी भुगतान का अनुरोध नहीं कर सकते।')
        : '';

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
            colors: [Color(0xFF173D31), Color(0xFF32634D)]),
        boxShadow: const [BoxShadow(color: Color(0x18214735), blurRadius: 14, offset: Offset(0, 5))],
      ),
      child: ClipRRect(borderRadius: BorderRadius.circular(22), child: Stack(children: [
        const Positioned(right: 0, top: 0, child: CustomPaint(size: Size(150, 112), painter: _BalanceLines())),
        Padding(
          padding: const EdgeInsets.fromLTRB(19, 18, 19, 18),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              const Icon(Icons.account_balance_wallet_outlined, color: Color(0xFFD9EDE0), size: 18),
              const SizedBox(width: 8),
              Expanded(child: Text(p.canRequest
                  ? t('Ready to withdraw', 'निकासी के लिए उपलब्ध')
                  : t('Payout balance', 'भुगतान बैलेंस'),
                  style: WorkerLook.title.copyWith(color: const Color(0xFFE0EEE5), fontWeight: FontWeight.w600))),
            ]),
            const SizedBox(height: 8),
            AnimatedSwitcher(
              duration: WorkerLook.motion(context, 240),
              layoutBuilder: (current, previous) => Stack(alignment: Alignment.centerLeft,
                  children: [...previous, if (current != null) current]),
              child: FittedBox(key: ValueKey(available), fit: BoxFit.scaleDown, alignment: Alignment.centerLeft,
                  child: Text(p.balance, style: const TextStyle(
                    fontSize: 32, letterSpacing: -.9, height: 1.18, fontWeight: FontWeight.w700, color: Colors.white,
                  ))),
            ),
            const SizedBox(height: 17),
            if (p.canRequest || busy)
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFFF1F9EC), foregroundColor: WorkerLook.forest,
                  disabledBackgroundColor: WorkerLook.soft, disabledForegroundColor: WorkerLook.forest,
                  minimumSize: const Size(48, 46),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
                ),
                onPressed: busy ? null : onRequest,
                icon: busy ? const SizedBox.square(dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2, color: WorkerLook.green))
                    : const Icon(Icons.north_east_rounded, size: 18),
                label: Text(busy ? t('Submitting…', 'भेज रहे हैं…') : t('Transfer to bank', 'बैंक में भेजें')),
              )
            else ...[
              if (progress) ...[
                TweenAnimationBuilder<double>(
                  tween: Tween<double>(begin: 0, end: available / target),
                  duration: WorkerLook.motion(context, 440), curve: Curves.easeOutCubic,
                  builder: (_, value, _) => LinearProgressIndicator(
                    value: value, minHeight: 5, borderRadius: BorderRadius.circular(6),
                    color: const Color(0xFFC8E6C1), backgroundColor: Colors.white24,
                    semanticsLabel: t('Payout minimum', 'निकासी की न्यूनतम राशि'),
                  ),
                ),
                const SizedBox(height: 9),
              ],
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (locked) ...[
                  const Icon(Icons.lock_outline_rounded, color: Colors.white, size: 16),
                  const SizedBox(width: 7),
                ],
                Expanded(child: Text(status, style: WorkerLook.small.copyWith(color: const Color(0xFFE0EEE5)))),
                if (p.available == null) IconButton(onPressed: onRetry, color: Colors.white,
                    tooltip: t('Refresh', 'रीफ़्रेश करें'), icon: const Icon(Icons.refresh_rounded)),
              ]),
            ],
          ]),
        ),
      ])),
    );
  }
}

class _BalanceLines extends CustomPainter {
  const _BalanceLines();

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()..style = PaintingStyle.stroke..strokeWidth = 1.1;
    for (var i = 0; i < 9; i++) {
      stroke.color = Colors.white.withValues(alpha: .13 - i * .012);
      canvas.drawCircle(Offset(size.width + 15, -27), 57.0 + i * 10, stroke);
    }
  }

  @override
  bool shouldRepaint(_BalanceLines oldDelegate) => false;
}

class _AmountRow extends StatelessWidget {
  const _AmountRow({required this.title, required this.amount, required this.detail, required this.icon, this.onTap});
  final String title, amount, detail;
  final IconData icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    child: Padding(padding: const EdgeInsets.all(14), child: Row(children: [
      WorkerIcon(icon, size: 34, color: onTap == null ? WorkerLook.green : WorkerLook.amber),
      const SizedBox(width: 11),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(alignment: WrapAlignment.spaceBetween, spacing: 10, runSpacing: 4, children: [
          Text(title, style: WorkerLook.title),
          Text(amount, style: WorkerLook.heading),
        ]),
        const SizedBox(height: 4),
        Text(detail, style: WorkerLook.small),
      ])),
      if (onTap != null) const Icon(Icons.chevron_right_rounded, size: 18, color: WorkerLook.muted),
    ])),
  );
}

class _LatestRequest extends StatelessWidget {
  const _LatestRequest({required this.payout});
  final JobPayout payout;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final row = payout.latest;
    final pending = payout.requested;
    final paid = row?['status'] == 'paid';
    final status = pending ? t('Payout requested', 'भुगतान का अनुरोध भेजा')
        : paid && '${row?['payout_reference']}'.startsWith('DEMO-') ? t('Demo transfer complete', 'डेमो ट्रांसफ़र पूरा')
        : paid ? t('Last payout sent', 'पिछला भुगतान भेजा गया')
        : row?['status'] == 'rejected' ? t('Payout declined', 'भुगतान अनुरोध अस्वीकृत')
        : t('Latest payout request', 'पिछला भुगतान अनुरोध');
    final amount = workerPaise(row?['amount']) ?? (pending ? payout.reserved : null);
    final reference = row?['payout_reference']?.toString().trim() ?? '';
    final note = row?['admin_note']?.toString().trim() ?? '';
    final dateKey = paid ? 'paid_at' : 'requested_at';
    final date = DateTime.tryParse(row?[dateKey]?.toString() ?? '');
    final details = [
      if (date != null) DateFormat('d MMM yyyy').format(date.toLocal()),
      if (pending) t('Awaiting payment', 'भुगतान बाकी है'),
    ];
    return Card(margin: EdgeInsets.zero, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _AmountRow(
        title: status, amount: workerMoney(amount), detail: details.join('  ·  '),
        icon: pending ? Icons.hourglass_top_rounded : paid ? Icons.task_alt_rounded : Icons.receipt_long_outlined,
      ),
      if (note.isNotEmpty && !paid)
        Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 14), child: Text(note, style: WorkerLook.small)),
      if (paid && reference.isNotEmpty)
        ExpansionTile(
          key: PageStorageKey(('transfer-reference', row?['id'] ?? reference)),
          dense: true,
          title: Text(t('Transfer reference', 'भुगतान का रेफ़रेंस'), style: WorkerLook.small),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          children: [SelectableText(reference, style: WorkerLook.title)],
        ),
    ]));
  }
}

class _LifetimeDetails extends StatelessWidget {
  const _LifetimeDetails({required this.payout, required this.onHistory});
  final JobPayout payout;
  final VoidCallback onHistory;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final p = payout;
    if (p.earned == 0 && p.paid == 0 && p.adjusted == 0 && p.remitted == 0) {
      return WorkerInfo(Icons.receipt_long_outlined, t('Your job earnings will appear here after settlement.',
          'सेटलमेंट के बाद आपकी कमाई यहाँ दिखेगी।'));
    }
    return Card(margin: EdgeInsets.zero, clipBehavior: Clip.antiAlias, child: ExpansionTile(
      key: const PageStorageKey('worker-lifetime-earnings'),
      tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      title: Text(t('All-time job earnings', 'अब तक की कुल कमाई'), style: WorkerLook.title),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const SizedBox(height: 5),
        Text(workerMoney(p.earned), style: WorkerLook.page),
        const SizedBox(height: 3),
        Text(t('After adjustments · Excludes estimates and holds',
            'कटौती के बाद · अनुमानित और रुकी राशि अलग हैं'), style: WorkerLook.small),
      ]),
      children: [
        const Divider(height: 18),
        for (final part in [
          (t('Payout balance', 'भुगतान बैलेंस'), p.available),
          (t('Requested', 'अनुरोध भेजा'), p.reserved),
          (t('Weekly payout', 'साप्ताहिक भुगतान'), p.weekly),
          (t('Transferred', 'खाते में मिला'), p.bankPaid),
          (t('Cash kept', 'अपने पास रखा नकद'), p.cashKept),
          (t('Used to clear cash dues', 'नकद बकाया चुकाया'), p.adjusted),
        ])
          if ((part.$2 ?? 0) != 0)
            Padding(padding: const EdgeInsets.symmetric(vertical: 5),
              child: WorkerAmounts(part.$1, workerMoney(part.$2))),
        if (p.remitted > 0) ...[
          const Divider(height: 20),
          WorkerAmounts(t('Cash returned separately', 'अलग से लौटाया नकद'), workerMoney(p.remitted)),
        ],
        const SizedBox(height: 8),
        TextButton.icon(
          onPressed: onHistory, icon: const Icon(Icons.receipt_long_outlined, size: 18),
          label: Text(t('View earning history', 'कमाई का इतिहास देखें')),
        ),
      ],
    ));
  }
}
