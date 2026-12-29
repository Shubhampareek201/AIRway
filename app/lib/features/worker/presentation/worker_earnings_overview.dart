import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/features/worker/presentation/worker_ui.dart';
import 'package:airway/features/worker/presentation/widgets/worker_payout_account.dart';

// Use the server's decimal strings for display and threshold arithmetic. Never
// infer a balance from the current page of history or add gross holds to net pay.
int? _paise(Object? amount) {
  final match = RegExp(r'^(-?)(\d+)(?:\.(\d{1,2}))?$').firstMatch('$amount');
  if (match == null) return null;
  final rupees = int.tryParse(match[2]!);
  if (rupees == null) return null;
  final value = rupees * 100 + int.parse((match[3] ?? '').padRight(2, '0'));
  return match[1] == '-' ? -value : value;
}

String _money(int? paise) => paise == null ? '—' : NumberFormat.currency(
  locale: 'en_IN', symbol: '₹', decimalDigits: paise % 100 == 0 ? 0 : 2,
).format(paise / 100);

class JobPayout {
  JobPayout(Map<String, dynamic> summary, Map<String, dynamic> withdrawal)
      : available = _paise(summary['available']),
        pending = _paise(summary['pending']) ?? 0,
        held = _paise(summary['on_hold_gross']) ?? 0,
        reserved = _paise(summary['reserved']) ?? 0,
        earned = _paise(summary['earned']),
        paid = _paise(summary['paid']),
        cashDue = _paise(summary['cod_remittance_due']) ?? 0,
        adjusted = _paise(summary['cod_remittance_adjusted']) ?? 0,
        remitted = _paise(summary['cod_cash_remitted']) ?? 0,
        minimum = _paise(withdrawal['minimum_amount']),
        latest = withdrawal['latest_request'] is Map
            ? Map<String, dynamic>.from(withdrawal['latest_request'] as Map) : null,
        _locked = withdrawal['locked'] == true,
        _eligible = withdrawal['can_request'] == true;

  final int? available, minimum, earned, paid;
  final int pending, held, reserved, cashDue, adjusted, remitted;
  final Map<String, dynamic>? latest;
  final bool _locked, _eligible;

  bool get requested => reserved > 0 || latest?['status'] == 'pending';
  bool get canRequest => _eligible && !_locked && !requested && cashDue == 0 && (available ?? 0) > 0;
  String get balance => _money(available);

  Future<bool> review(BuildContext context, String upi) async {
    final t = AirwayText.tr;
    return await showModalBottomSheet<bool>(
      context: context, isScrollControlled: true, useSafeArea: true,
      backgroundColor: Colors.white, constraints: const BoxConstraints(maxWidth: 560),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (sheet) => SafeArea(top: false, child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(t('Review payout', 'भुगतान की जाँच करें'), style: WorkerLook.page),
          const SizedBox(height: 18),
          Container(
            decoration: const BoxDecoration(color: WorkerLook.soft, borderRadius: WorkerLook.corners),
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(t('Full payout balance', 'भुगतान की पूरी राशि'), style: WorkerLook.small),
              Text(balance, style: WorkerLook.page.copyWith(fontSize: 26, color: WorkerLook.forest)),
              const Divider(height: 24),
              Text(t('Payout UPI ID', 'भुगतान की UPI ID'), style: WorkerLook.small),
              Text(upi.isEmpty ? t('No UPI ID added', 'UPI ID नहीं जोड़ी गई है') : upi,
                  style: WorkerLook.heading),
            ]),
          ),
          const SizedBox(height: 16),
          if (upi.isEmpty) Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(t('For a UPI payout, go back and add your ID first.',
                'UPI से भुगतान के लिए वापस जाकर पहले अपनी ID जोड़ें।'),
                style: WorkerLook.title.copyWith(color: WorkerLook.amber)),
          ),
          Text(t('AIRway will reserve the full available balance. You can request another payout after the team processes this one and unlocks withdrawals.',
              'AIRway पूरी उपलब्ध राशि इस अनुरोध के लिए अलग रखेगा। टीम की कार्रवाई और निकासी दोबारा खुलने के बाद ही अगला अनुरोध भेज सकेंगे।'),
              style: WorkerLook.small.copyWith(fontSize: 13)),
          const SizedBox(height: 20),
          FilledButton(
            onPressed: () => Navigator.pop(sheet, true),
            style: FilledButton.styleFrom(backgroundColor: WorkerLook.green, minimumSize: const Size(48, 50)),
            child: Text(t('Request $balance', '$balance का अनुरोध करें')),
          ),
          TextButton(onPressed: () => Navigator.pop(sheet, false), child: Text(t('Go back', 'वापस जाएँ'))),
        ]),
      )),
    ) ?? false;
  }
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
      account,
      if (p.latest != null || p.reserved > 0) ...[
        const SizedBox(height: 12),
        _LatestRequest(payout: p),
      ],
      if (p.pending > 0 || p.held > 0) ...[
        const SizedBox(height: 22),
        Text(t('Not yet available', 'अभी उपलब्ध नहीं'), style: WorkerLook.heading),
        const SizedBox(height: 9),
        Card(margin: EdgeInsets.zero, clipBehavior: Clip.antiAlias, child: Column(children: [
          if (p.pending > 0)
            _AmountRow(
              icon: Icons.schedule_rounded, title: t('Pending settlement', 'सेटलमेंट बाकी'),
              amount: _money(p.pending), onTap: () => onHistory('pending'),
              detail: t('View jobs awaiting settlement.', 'सेटलमेंट के लिए बाकी काम देखें।'),
            ),
          if (p.pending > 0 && p.held > 0) const Divider(height: 1, indent: 58),
          if (p.held > 0)
            _AmountRow(
              icon: Icons.pause_circle_outline_rounded, title: t('On hold', 'रोक लगी है'),
              amount: _money(p.held), onTap: () => onHistory('on_hold'),
              detail: t('Service value before deductions. View jobs.', 'कटौती से पहले सेवा का मूल्य। काम देखें।'),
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
        : p.cashDue > 0
            ? t('${_money(p.cashDue)} cash due to AIRway. Eligible earnings will clear this before payouts resume.',
                'AIRway का ${_money(p.cashDue)} नकद बकाया है। अगली योग्य कमाई से बकाया कटने तक निकासी रुकी है।')
        : p.requested
            ? t('Your pending payout is separate from this balance.',
                'अनुरोध की गई राशि इस बैलेंस से अलग है।')
        : p._locked
            ? t('Payouts are paused until AIRway reopens withdrawals.',
                'AIRway की ओर से निकासी दोबारा खुलने तक भुगतान रुका है।')
        : progress
            ? t('${_money(target - available)} more to reach the ${_money(target)} minimum',
                '${_money(target)} की न्यूनतम राशि के लिए ${_money(target - available)} और चाहिए')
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
                label: Text(busy ? t('Submitting…', 'भेज रहे हैं…') : t('Request payout', 'भुगतान माँगें')),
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
        : paid ? t('Last payout sent', 'पिछला भुगतान भेजा गया')
        : row?['status'] == 'rejected' ? t('Payout declined', 'भुगतान अनुरोध अस्वीकृत')
        : t('Latest payout request', 'पिछला भुगतान अनुरोध');
    final amount = _paise(row?['amount']) ?? (pending ? payout.reserved : null);
    final reference = row?['payout_reference']?.toString().trim() ?? '';
    final note = row?['admin_note']?.toString().trim() ?? '';
    final date = DateTime.tryParse((paid ? row?['paid_at'] : row?['requested_at'])?.toString() ?? '');
    final details = [
      if (row?['id'] != null) '#${row!['id']}',
      if (date != null) DateFormat('d MMM yyyy').format(date.toLocal()),
      if (pending) t('Awaiting payment', 'भुगतान बाकी है'),
    ];
    return Card(margin: EdgeInsets.zero, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _AmountRow(
        title: status, amount: _money(amount), detail: details.join('  ·  '),
        icon: pending ? Icons.hourglass_top_rounded : paid ? Icons.task_alt_rounded : Icons.receipt_long_outlined,
      ),
      if (reference.isNotEmpty || note.isNotEmpty)
        Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 14), child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (reference.isNotEmpty) SelectableText('UTR · $reference', style: WorkerLook.title),
            if (note.isNotEmpty) Text(note, style: WorkerLook.small),
          ],
        )),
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
        Text(_money(p.earned), style: WorkerLook.page),
        const SizedBox(height: 3),
        Text(t('Includes past payouts and cash kept from jobs.',
            'इसमें पहले मिले भुगतान और काम से मिला नकद भी शामिल है।'), style: WorkerLook.small),
      ]),
      children: [
        const Divider(height: 18),
        WorkerAmounts(t('Paid to you', 'आपको मिला भुगतान'), _money(p.paid)),
        const SizedBox(height: 4),
        Text(t('Includes transfers and cash you kept. Jobs in weekly settlement appear in History.',
            'इसमें बैंक में मिला भुगतान और आपके पास रहा नकद शामिल है। साप्ताहिक सेटलमेंट वाले काम इतिहास में देखें।'),
            style: WorkerLook.small),
        if (p.adjusted > 0) ...[
          const SizedBox(height: 14),
          WorkerAmounts(t('Used to clear COD dues', 'COD बकाये में कटौती'), _money(p.adjusted)),
          const SizedBox(height: 4),
          Text(t('Part of lifetime earnings used to settle cash owed to AIRway.',
              'यह कमाई AIRway का नकद बकाया चुकाने में लगी।'), style: WorkerLook.small),
        ],
        if (p.remitted > 0) ...[
          const Divider(height: 20),
          WorkerAmounts(t('Cash returned to AIRway', 'AIRway को लौटाया नकद'), _money(p.remitted)),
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
