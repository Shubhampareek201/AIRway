import 'package:intl/intl.dart';

List<Map<String, dynamic>> moneyRows(dynamic raw) => raw is List
    ? raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
    : [];

Map<String, dynamic> moneySummary(Map<String, dynamic> order) =>
    order['money'] is Map ? Map<String, dynamic>.from(order['money']) : {};

/// Accept decimal rupees without converting through binary floating point.
int? parsePaise(dynamic raw) {
  final value = raw?.toString().trim() ?? '';
  if (!RegExp(r'^(?:[0-9]{1,12}(?:\.[0-9]{0,2})?|\.[0-9]{1,2})$').hasMatch(value)) {
    return null;
  }
  final parts = value.split('.');
  final whole = parts.first.isEmpty ? 0 : int.parse(parts.first);
  final fraction = parts.length == 1 ? 0 : int.parse(parts.last.padRight(2, '0'));
  return whole * 100 + fraction;
}

bool needsPaymentCheck(Map<String, dynamic> attempt) =>
    const {'pending', 'failed'}.contains(attempt['status']) &&
    const {'checking', 'processing', 'unavailable', 'review'}.contains(attempt['check_state']);

bool paymentOnHold(dynamic payments, String stage, {int? groupId, int? extraId}) =>
    moneyRows(payments).any((p) => p['stage'] == stage &&
        p['appointment_group_id'] == groupId && p['extra_work_id'] == extraId &&
        needsPaymentCheck(p));

int paise(dynamic raw) => parsePaise(raw) ?? 0;

String decimalAmount(int value) =>
    '${value < 0 ? '-' : ''}${value.abs() ~/ 100}.${(value.abs() % 100).toString().padLeft(2, '0')}';

String rupees(dynamic value) => '₹${decimalAmount(paise(value))}';

String moneyDate(dynamic value) {
  final date = DateTime.tryParse(value?.toString() ?? '');
  return date == null ? '' : DateFormat('d MMM y, h:mm a').format(date.toLocal());
}

String stageName(dynamic stage) => switch (stage) {
  'advance' => 'Advance',
  'balance' => 'Balance',
  'extra_work' => 'Extra work',
  _ => 'Order payment',
};

String offerLine(Map<String, dynamic> offer) => [
  offer['name'] ?? 'Offer',
  if (paise(offer['discount_amount']) > 0) '−${rupees(offer['discount_amount'])}',
  if (offer['status'] == 'reserved') 'Reserved',
  if (offer['status'] == 'redeemed') 'Applied',
].join(' · ');

bool hasRefund(Map<String, dynamic> m) =>
    ['refund_pending', 'refunded', 'refund_review', 'reversal_pending', 'reversal_review', 'reversed']
        .any((key) => paise(m[key]) > 0);

String refundSummary(Map<String, dynamic> m) => [
  if (paise(m['refund_review']) > 0) 'Refund needs review ${rupees(m['refund_review'])}',
  if (paise(m['refund_pending']) > 0) 'Refund pending ${rupees(m['refund_pending'])}',
  if (paise(m['refunded']) > 0) 'Refunded ${rupees(m['refunded'])}',
  if (paise(m['reversal_review']) > 0) 'Reversal needs review ${rupees(m['reversal_review'])}',
  if (paise(m['reversal_pending']) > 0) 'Reversal pending ${rupees(m['reversal_pending'])}',
  if (paise(m['reversed']) > 0) 'Reversed ${rupees(m['reversed'])}',
].join(' · ');

String paymentSummary(Map<String, dynamic> order) {
  final m = moneySummary(order);
  if (m['cancelled'] == true || order['status'] == 'cancelled') return 'Cancelled';
  if (paise(m['checking']) > 0 && paise(m['due_now']) == 0) return 'Payment status pending';
  if (m['checkout_expired'] == true) {
    return order['checkout_expiry_kind'] == 'payment_attempt' ? 'Payment status pending' : 'Checkout expired';
  }
  if (paise(m['cash_pending']) > 0 && paise(m['due_now']) == 0) return 'Review cash · ${rupees(m['cash_pending'])}';
  if (paise(m['due_now']) > 0) return 'Due now ${rupees(m['due_now'])}';
  if (m['fully_paid'] == true) return hasRefund(m) ? 'No payment due' : 'Fully paid';
  if (paise(m['due_later']) > 0) return 'Due later ${rupees(m['due_later'])}';
  if (order['ready_for_advance'] == true) return 'Advance due';
  if (order['ready_for_payment'] == true) return 'Payment due';
  if (order['advance_paid'] == true) return 'Advance paid';
  if (order['legacy_paid'] == true) return 'Paid';
  return 'Awaiting confirmation';
}

String _status(dynamic value) => switch (value) {
  'uncertain' || 'failed' => 'Needs review',
  'credited' => 'Credited',
  'processed' => 'Processed',
  'submitted' => 'Submitted',
  'processing' => 'Processing',
  _ => 'Pending',
};

String refundWindow(Map<String, dynamic> refund) {
  final start = DateTime.tryParse(refund['expected_credit_from']?.toString() ?? '');
  final end = DateTime.tryParse(refund['expected_credit_by']?.toString() ?? '');
  if (start == null || end == null || start.isAfter(end)) return '';
  final first = DateFormat(start.year == end.year ? 'd MMM' : 'd MMM y').format(start);
  return '$first – ${DateFormat('d MMM y').format(end)}';
}

String refundDetails(Map<String, dynamic> r) {
  String route(String name, String key, String date) {
    final when = moneyDate(r[date]);
    final state = r['${key}_status'] ?? r['status'];
    return '$name  ${rupees(r['${key}_amount'])} · ${_status(state)}${when.isEmpty ? '' : ' · $when'}';
  }
  final review = [r['status'], r['wallet_status'], r['gateway_status']]
      .any((s) => s == 'failed' || s == 'uncertain');
  return [
    'Refund #${r['id']} · ${rupees(r['amount'])} · ${_status(r['status'])}',
    if (r['booking_id'] != null) 'Booking #${r['booking_id']}',
    if (r['created_at'] != null) 'Requested ${moneyDate(r['created_at'])}',
    if (r['reason'] != null) (switch (r['reason']) {
      'customer_cancellation' => 'Service cancelled',
      'platform_unfulfilled' => 'Service unavailable',
      'recurring_plan_cancellation' => 'Unused visits',
      'dispute_resolution' => 'Dispute resolution',
      _ => 'Order adjustment',
    }),
    if (r['payment_id'] != null) 'Payment #${r['payment_id']}',
    if (paise(r['wallet_amount']) > 0) route('AIRway wallet', 'wallet', 'wallet_credited_at'),
    if (paise(r['gateway_amount']) > 0) route('Original payment method', 'gateway', 'gateway_processed_at'),
    if (r['gateway_refund_id'] != null) 'Refund reference  ${r['gateway_refund_id']}',
    if (r['online_step'] == 'credited' && r['customer_received_at'] != null)
      'Receipt confirmed by you · ${moneyDate(r['customer_received_at'])}'
    else if (!review && refundWindow(r).isNotEmpty)
      'Estimated bank credit · ${refundWindow(r)}',
    if (review) 'Contact AIRway support with this refund number.',
  ].join('\n');
}

String paymentDetails(Map<String, dynamic> p, {String? appointment}) {
  final reversed = p['status'] == 'refunded';
  final state = switch (p['status']) {
    'paid' => 'Paid',
    'failed' => 'Failed',
    'cancelled' => 'Cancelled',
    'refunded' when p['reversal_status'] == 'failed' => 'Reversal needs review',
    'refunded' => ['processed', 'already_refunded'].contains(p['reversal_status'])
        ? 'Reversed' : 'Reversal pending',
    _ => 'Awaiting confirmation',
  };
  final when = moneyDate(p['ended_at'] ?? p['paid_at'] ?? p['failed_at'] ?? p['created_at']);
  return [
    [
      if (p['id'] != null) '${stageName(p['stage'])} #${p['id']}' else 'Earlier attempt',
      if (appointment != null) 'Appointment #$appointment',
      if (p['extra_work_id'] != null) 'Work #${p['extra_work_id']}',
      rupees(p['amount']), state,
    ].join(' · '),
    if (when.isNotEmpty) when,
    [
      if (paise(p['wallet_amount']) > 0) 'Wallet ${rupees(p['wallet_amount'])}',
      if (paise(p['online_amount']) > 0) 'Online ${rupees(p['online_amount'])}',
      if (paise(p['cash_amount']) > 0) 'Cash ${rupees(p['cash_amount'])}',
    ].join('  +  '),
    if (paise(p['cancellation_fee']) > 0) 'Cancellation fee retained  ${rupees(p['cancellation_fee'])}',
    if (p['transaction_id'] != null) 'Transaction  ${p['transaction_id']}',
    if (reversed && p['reversal_reference'] != null) 'Reversal  ${p['reversal_reference']}',
    if (p['status'] == 'pending') 'If debited, wait for confirmation before paying again.',
    for (final old in moneyRows(p['previous_attempts']).reversed) paymentDetails(old),
  ].where((s) => s.isNotEmpty).join('\n');
}

List<String> paymentHistory(Map<String, dynamic> order) {
  final groups = {
    for (final g in moneyRows(order['appointment_groups'])) g['id']: g['group_number']?.toString(),
  };
  return [
    for (final p in moneyRows(order['payments']))
      paymentDetails(p, appointment: groups[p['appointment_group_id']]),
  ];
}

String cancellationPreview(List<Map<String, dynamic>> rows) {
  final estimates = rows.map((r) => r['cancellation_policy']?['estimate']).whereType<Map>().toList();
  if (estimates.isEmpty || estimates.length != rows.length) return '';
  int sum(String key) => estimates.fold<int>(0, (n, e) => n + paise(e[key]));
  return '\n\n' + [
    'Estimated refund  ₹${decimalAmount(sum('amount'))}',
    if (sum('wallet_amount') > 0) 'To AIRway wallet  ₹${decimalAmount(sum('wallet_amount'))}',
    if (sum('gateway_amount') > 0) 'To original method  ₹${decimalAmount(sum('gateway_amount'))}',
    'Cancellation fee  ₹${decimalAmount(sum('fee'))}',
    'Final amounts depend on payment and cancellation time.',
  ].join('\n');
}

bool matchesPaymentSearch(Map<String, dynamic> order, String search) {
  final query = search.trim().toLowerCase();
  if (query.isEmpty) return true;
  final id = order['id']?.toString() ?? '';
  if (query.startsWith('#')) return id == query.substring(1).trim();
  return id.contains(query) ||
      moneyRows(order['items']).any((item) => ['service_title', 'variant_title']
          .any((key) => item[key]?.toString().toLowerCase().contains(query) == true)) ||
      moneyRows(order['campaigns']).any((offer) =>
          offer['name']?.toString().toLowerCase().contains(query) == true);
}
