import 'package:airway/features/notification/data/push_notification_service.dart';
import 'package:airway/core/widgets/airway_motion.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:airway/core/widgets/customer_ui.dart';
import 'dart:async';
import 'order_statement.dart';
import 'package:airway/features/payment/presentation/order_bill.dart';
import 'package:airway/features/account/presentation/help_support_screen.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'booking_ui.dart';
import 'booking_sheets.dart';
import 'package:flutter/material.dart';
import 'package:razorpay_flutter/razorpay_flutter.dart';
import 'package:airway/features/booking/data/booking_api.dart';
import 'package:airway/features/catalog/presentation/service_detail_screen.dart';
import 'package:airway/features/booking/presentation/booking_list_screen.dart';
import 'package:airway/features/booking/presentation/booking_tracking_screen.dart';
import 'package:airway/features/booking/presentation/booking_schedule_screen.dart';
import 'package:airway/features/payment/data/payment_api.dart';
import 'package:airway/features/payment/data/customer_money.dart';
import 'package:airway/features/payment/presentation/order_money_panel.dart';
import 'package:airway/features/wallet/wallet_policy.dart';
import 'package:airway/features/ratings/data/rating_api.dart';
import 'package:airway/core/localization/airway_text.dart';

class CustomerOrderScreen extends StatefulWidget {
  final int orderId;
  final bool fromBookings;
  final bool openPayments;
  const CustomerOrderScreen({
    super.key, required this.orderId, this.fromBookings = false, this.openPayments = false,
  });

  @override
  State<CustomerOrderScreen> createState() => _CustomerOrderScreenState();
}

class _CustomerOrderScreenState extends State<CustomerOrderScreen> with WidgetsBindingObserver {
  static const accent = AirwayColors.primary;
  static const ink = CustomerUi.ink;
  static const sub = CustomerUi.sub;
  static const pale = AirwayColors.primarySoft;
  static const line = CustomerUi.line;
  GlobalKey? _selectedVisit;
  final _rowsById = <String, GlobalKey>{};
  late int _section = widget.openPayments ? 2 : 0;
  bool _editing = false;
  Timer? _checkoutTimer;
  StreamSubscription<RemoteMessage>? _visitUpdates;

  GlobalKey _rowKey(Map row) =>
      _rowsById.putIfAbsent(row['booking_id'].toString(), () => GlobalKey());

  void _go(int section, {GlobalKey? target}) {
    FocusScope.of(context).unfocus();
    setState(() {
      _section = section;
      if (target != null) _selectedVisit = target;
    });
    if (target == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final anchor = target.currentContext;
      if (!mounted || anchor == null) return;
      Scrollable.ensureVisible(anchor, duration: CustomerUi.motion(context, 260),
          curve: Curves.easeOutCubic);
    });
  }

  bool get _busy => _editing || paying || _checking != null;

  Future<void> _edit(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _editing = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _editing = false);
    }
  }

  Future<void> _bookings() async {
    await Navigator.push<void>(context, MaterialPageRoute(builder: (_) => const BookingListScreen()));
    if (mounted && !paying && _checking == null) await loadOrder(showLoader: false);
  }

  Widget _shortcuts() => BookingTabs(index: _section, onChange: (value) => _go(value));

  final Razorpay razorpay = Razorpay();
  Map<String, dynamic>? order;
  List<Map<String, dynamic>> disputes = [];
  bool _disputesLoaded = false;
  final Set<int> _reworkResponding = {};
  bool loading = true;
  bool paying = false;
  bool _quoteResponding = false;
  bool _rescheduling = false;
  int? _currentExtraWorkId;
  int? _extraWorkBusyId;
  String _currentPaymentStage = 'advance';
  String? error;
  Timer? refreshTimer;
  int _loadVersion = 0;
  int? _checking;
  final _requestingHelp = <int>{};

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted && !_busy &&
        ModalRoute.of(context)?.isCurrent == true) {
      loadOrder(showLoader: false);
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    razorpay.on(Razorpay.EVENT_PAYMENT_SUCCESS, onPaymentSuccess);
    razorpay.on(Razorpay.EVENT_PAYMENT_ERROR, onPaymentError);
    razorpay.on(Razorpay.EVENT_EXTERNAL_WALLET, onExternalWallet);
    loadOrder();
    _visitUpdates = PushNotificationService.messages.listen((message) {
      if (mounted && !_busy && !loading && ModalRoute.of(context)?.isCurrent == true &&
          message.data['order_id']?.toString() == widget.orderId.toString() &&
          const {'customer_worker_arrived', 'customer_visit_started', 'customer_completion_otp',
              'customer_visit_completed', 'booking_availability', 'booking_expired', 'booking_review', 'cash_review'}.contains(message.data['notification_kind'])) {
        unawaited(loadOrder(showLoader: false));
      }
    });
    refreshTimer = Timer.periodic(const Duration(seconds: 25), (_) {
      if (mounted && !_busy && ModalRoute.of(context)?.isCurrent == true &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        loadOrder(showLoader: false);
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _visitUpdates?.cancel();
    refreshTimer?.cancel();
    _checkoutTimer?.cancel();
    razorpay.clear();
    super.dispose();
  }

  Future<void> loadOrder({bool showLoader = true}) async {
    final version = ++_loadVersion;
    if (showLoader && mounted) setState(() { loading = true; error = null; });
    try {
      final result = await BookingApi.request('/api/v1/bookings/orders/' + widget.orderId.toString() + '/');
      if (!mounted || version != _loadVersion) return;
      setState(() { order = Map<String, dynamic>.from(result); loading = false; error = null; });
      _checkoutTimer?.cancel();
      final expiry = DateTime.tryParse(order?['checkout_expires_at']?.toString() ?? '');
      final remaining = expiry?.difference(DateTime.now());
      if (order?['ready_for_advance'] == true && remaining != null && remaining > Duration.zero) {
        _checkoutTimer = Timer(remaining + const Duration(milliseconds: 50), () {
          if (!mounted) return;
          setState(() {});
          if (!_busy) loadOrder(showLoader: false);
        });
      }
      await loadDisputes(force: showLoader || _section == 1);
    } catch (e) {
      if (!mounted || version != _loadVersion) return;
      setState(() {
        loading = false;
        error = AirwayText.tr('Check your connection and refresh before paying.',
            'भुगतान से पहले अपना कनेक्शन जाँचें और पेज रीफ़्रेश करें।');
      });
    }
  }

  double amount(dynamic value) => double.tryParse(value?.toString() ?? '') ?? 0;

  Future<int?> reviewStage(String stage, int due, {
    int? groupId, int? extraId, String? appointment, bool cashAvailable = false,
  }) async {
    if (paying || due <= 0 || !mounted || _checking != null ||
        paymentOnHold(order?['payments'], stage, groupId: groupId, extraId: extraId)) return null;
    setState(() => paying = true);
    final attempts = moneyRows(order?['payments']).where((p) =>
        p['stage'] == stage && p['status'] == 'pending' &&
        p['appointment_group_id'] == groupId && p['extra_work_id'] == extraId);
    int? available;
    if (WalletPolicy.allows(stage) && attempts.isEmpty) {
      try {
        final data = await BookingApi.request('/api/v1/wallet/balance/');
        available = parsePaise(data['balance']);
      } catch (_) {
        // The customer can still choose to pay the balance online.
      }
    }
    if (!mounted) return null;
    final selected = await reviewPayment(context,
      stage: stage,
      title: appointment != null ? 'Appointment #$appointment · Balance'
          : extraId != null ? 'Extra work #$extraId' : stageName(stage),
      due: due, available: available, pending: attempts.isEmpty ? null : attempts.first,
      cashAvailable: cashAvailable,
      later: stage == 'advance' ? parsePaise(moneySummary(order!)['due_later']) : null,
    );
    if (selected == null && mounted) {
      setState(() => paying = false);
      loadOrder(showLoader: false);
    }
    return selected;
  }

  Future<void> reviewCash(Map<String, dynamic> receipt, bool confirmed) async {
    if (paying || _checking != null) return;
    final amount = rupees(receipt['amount']);
    final t = AirwayText.tr;
    setState(() => paying = true);
    try {
      final accepted = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text(confirmed ? t('Confirm $amount cash?', '$amount नकद दिए?')
              : t('Decline this report?', 'इस जानकारी को अस्वीकार करें?')),
          content: Text(confirmed
              ? t('Confirm only if you handed $amount to the professional. Your wallet and bank will not be charged.',
                  'तभी पुष्टि करें जब आपने प्रोफ़ेशनल को $amount नकद दिए हों। वॉलेट या बैंक से पैसे नहीं कटेंगे।')
              : t('The balance will stay open. If you paid a different amount, contact support before paying again.',
                  'शेष राशि बकाया रहेगी। अगर आपने कोई और राशि दी है तो दोबारा भुगतान से पहले सहायता लें।')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t('Back', 'वापस'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true),
                child: Text(confirmed ? t('I paid $amount', 'मैंने $amount दिए') : t('Decline report', 'अस्वीकार करें'))),
          ],
        ),
      );
      if (accepted != true || !mounted) return;
      final result = await PaymentApi.reviewCash(widget.orderId, receipt['id'].toString(),
          receipt['amount'].toString(), confirmed: confirmed);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
        result['status'] == 'confirmed' ? t('Cash payment confirmed.', 'नकद भुगतान दर्ज हुआ।')
            : t('Report declined. Balance still due.', 'जानकारी अस्वीकार की गई। भुगतान बाकी है।'),
      )));
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
        t('Check the latest payment status before trying again.', 'दोबारा कोशिश से पहले भुगतान की स्थिति देखें।'),
      )));
    } finally {
      if (mounted) {
        await loadOrder(showLoader: false);
        if (mounted) setState(() => paying = false);
      }
    }
  }


  Future<void> respondToExtraWork(Map<String, dynamic> proposal, String decision, {String? paymentChoice}) async {
    final id = int.tryParse(proposal['id']?.toString() ?? '');
    if (id == null || _extraWorkBusyId != null) return;
    setState(() => _extraWorkBusyId = id);
    try {
      final result = await BookingApi.request(
        '/api/v1/bookings/extra-work/' + id.toString() + '/decision/',
        method: 'POST',
        data: {'decision': decision, if (paymentChoice != null) 'payment_choice': paymentChoice},
      );
      await loadOrder(showLoader: false);
      if (!mounted) return;
      if (decision == 'approve' && paymentChoice == 'separate') {
        await startExtraWorkPayment(result);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(decision == 'reject' ? 'Extra-work request rejected.' : 'Approved amount will be included in this appointment’s final balance.'),
        ));
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not update extra-work request: ' + e.toString())));
      await loadOrder(showLoader: false);
    } finally {
      if (mounted) setState(() => _extraWorkBusyId = null);
    }
  }

  Future<void> startExtraWorkPayment(Map<String, dynamic> proposal) async {
    final id = int.tryParse(proposal['id']?.toString() ?? '');
    final due = paise(proposal['total_amount']);
    if (id == null || due <= 0 || paying) return;
    final confirmed = await reviewStage('extra_work', due, extraId: id);
    if (confirmed == null || !mounted) return;
    _currentExtraWorkId = id;
    try {
      final payment = await PaymentApi.createExtraWorkPayment(id, expectedAmount: decimalAmount(due));
      if (!mounted) return;
      if (payment['already_paid'] == true || payment['payment_status']?.toString() == 'paid') {
        setState(() { paying = false; _currentExtraWorkId = null; });
        await loadOrder(showLoader: false);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AirwayText.tr('Extra-work payment is complete.', 'अतिरिक्त काम का भुगतान पूरा हुआ।'))));
        return;
      }
      final gatewayOrderId = payment['order_id']?.toString() ?? '';
      final key = payment['key_id']?.toString() ?? '';
      if (gatewayOrderId.isEmpty || key.isEmpty) throw Exception('Payment gateway order could not be initialized.');
      razorpay.open({
        'key': key, 'amount': payment['amount'], 'currency': payment['currency'] ?? 'INR',
        'name': 'AIRway', 'description': 'Approved extra work #' + id.toString(),
        'order_id': gatewayOrderId, 'theme': {'color': '#075B43'},
      });
    } catch (e) {
      if (mounted) {
        setState(() { paying = false; _currentExtraWorkId = null; });
        await loadOrder(showLoader: false);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not start extra-work payment: ' + e.toString())));
      }
    }
  }

  Widget _extraWorkRefundSection(
    Map<String, dynamic> row,
    Map<String, dynamic> proposal,
  ) {
    final proposalId = proposal['id']?.toString();
    final refunds = (row['refunds'] as List? ?? [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .where((refund) => refund['extra_work_id']?.toString() == proposalId)
        .toList();
    if (refunds.isEmpty) return const SizedBox.shrink();
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: pale,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const Icon(Icons.account_balance_wallet_outlined, size: 16, color: accent),
            const SizedBox(width: 6),
            const Text(
              'Refund for this additional work',
              style: TextStyle(fontWeight: FontWeight.w800, color: ink, fontSize: 12),
            ),
          ]),
          const SizedBox(height: 7),
          for (var index = 0; index < refunds.length; index++) ...[
            if (index > 0) const Divider(height: 12, color: line),
            _refundRow(refunds[index]),
          ],
        ],
      ),
    );
  }

  Widget extraWorkSection(Map<String, dynamic> row) {
    final proposals = (row['extra_work'] as List? ?? []).whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item)).toList();
    if (proposals.isEmpty) return const SizedBox.shrink();
    final groups = moneyRows(order?['appointment_groups']);
    final group = groups.where((g) => g['id'] == row['appointment_group_id']).firstOrNull;
    final due = group != null ? paise(group['balance_due'])
        : groups.isEmpty ? paise(order?['balance_due']) : 0;
    final canCombine = order?['is_staged_payment'] == true && due > 0 &&
        group?['balance_paid'] != true && row['booking_mode'] != 'inspection' &&
        row['quote'] == null;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 12),
      for (final proposal in proposals)
        Container(
          margin: const EdgeInsets.only(bottom: 8), padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(color: const Color(0xFFF7FAF8), borderRadius: BorderRadius.circular(15), border: Border.all(color: AirwayColors.border)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Icon(Icons.add_task_rounded, color: accent, size: 18), const SizedBox(width: 7),
              Expanded(child: Text(AirwayText.tr('Additional work request', 'अतिरिक्त काम का अनुरोध'), style: TextStyle(fontWeight: FontWeight.w900, color: ink))),
              Text('₹' + amount(proposal['total_amount']).toStringAsFixed(2), style: const TextStyle(fontWeight: FontWeight.w900, color: ink)),
            ]),
            const SizedBox(height: 7),
            Text(proposal['reason']?.toString() ?? '', style: const TextStyle(color: sub, fontSize: 13)),
            for (final item in (proposal['line_items'] as List? ?? []).whereType<Map>())
              Padding(padding: const EdgeInsets.only(top: 5), child: Row(children: [
                Expanded(child: Text(item['description'].toString() + ' × ' + item['quantity'].toString(), style: const TextStyle(color: ink, fontSize: 12))),
                Text('₹' + amount(item['line_total']).toStringAsFixed(2), style: const TextStyle(color: ink, fontSize: 12, fontWeight: FontWeight.w700)),
              ])),
            if (paise(proposal['tax_amount']) > 0)
              Padding(padding: const EdgeInsets.only(top: 5), child: Text(
                'Subtotal ${rupees(proposal['subtotal'])}  +  Tax ${rupees(proposal['tax_amount'])}',
                style: const TextStyle(color: sub, fontSize: 12))),
            if ((proposal['additional_duration_minutes'] as num? ?? 0) > 0)
              Padding(padding: const EdgeInsets.only(top: 5), child: Text('Additional time: ' + proposal['additional_duration_minutes'].toString() + ' minutes', style: const TextStyle(color: sub, fontSize: 12))),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: AirwayColors.primarySoft,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Text(
                proposal['status'] == 'pending_customer' ? AirwayText.tr('Awaiting your decision', 'आपके निर्णय का इंतज़ार है')
                  : proposal['status'] == 'approved'
                    ? AirwayText.tr('Approved', 'मंज़ूर') + ' • ' + (proposal['payment_choice'] == 'separate' ? AirwayText.tr('Separate payment', 'अलग भुगतान') : AirwayText.tr('Added to appointment balance', 'अपॉइंटमेंट की शेष राशि में जोड़ा गया')) + ' • ' + (proposal['payment_status'] == 'paid' ? AirwayText.tr('Paid', 'भुगतान हुआ') : AirwayText.tr('Payment pending', 'भुगतान लंबित'))
                    : 'Request ' + proposal['status'].toString(),
                style: const TextStyle(color: accent, fontSize: 12, fontWeight: FontWeight.w800),
              ),
            ),
            _extraWorkRefundSection(row, proposal),
            if (row['booking_status'] != 'cancelled' && proposal['status'] == 'pending_customer') ...[
              const SizedBox(height: 10),
              if (_extraWorkBusyId == proposal['id'])
                const Center(child: CircularProgressIndicator())
              else
                Wrap(spacing: 8, children: [
                  OutlinedButton(onPressed: () => respondToExtraWork(proposal, 'reject'), child: Text(AirwayText.tr('Reject', 'अस्वीकार करें'))),
                  FilledButton(onPressed: () => showDialog<String>(
                    context: context,
                    builder: (dialogContext) => AlertDialog(
                      scrollable: true,
                      title: Text(AirwayText.tr('Approve extra work · ${rupees(proposal['total_amount'])}', 'अतिरिक्त काम मंज़ूर करें · ${rupees(proposal['total_amount'])}')),
                      content: Column(mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(AirwayText.tr('Additional work  ·  ${rupees(proposal['subtotal'])}', 'अतिरिक्त काम · ${rupees(proposal['subtotal'])}')),
                        Text(AirwayText.tr('Tax  ·  ${rupees(proposal['tax_amount'])}', 'कर · ${rupees(proposal['tax_amount'])}')),
                        const Divider(),
                        if (canCombine) ...[
                          Text(AirwayText.tr('Current visit balance  ·  ₹${decimalAmount(due)}', 'वर्तमान विज़िट की शेष राशि · ₹${decimalAmount(due)}')),
                          Text(AirwayText.tr('After completion OTP  ·  ₹${decimalAmount(due + paise(proposal['total_amount']))}', 'समाप्ति OTP के बाद · ₹${decimalAmount(due + paise(proposal['total_amount']))}'),
                            style: const TextStyle(color: accent, fontWeight: FontWeight.w800)),
                          const SizedBox(height: 8),
                          Text(AirwayText.tr('Your advance stays the same. Or pay only the extra amount online now.', 'अग्रिम राशि वही रहेगी। या केवल अतिरिक्त राशि अभी ऑनलाइन दें।')),
                        ] else Text(AirwayText.tr('Pay this extra amount separately online before completion.', 'काम पूरा होने से पहले यह अतिरिक्त राशि अलग से ऑनलाइन दें।')),
                        const SizedBox(height: 8),
                        Text(WalletPolicy.separate, style: const TextStyle(color: sub, fontSize: 12)),
                      ]),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(dialogContext), child: Text(AirwayText.tr('Back', 'वापस'))),
                        TextButton(onPressed: () => Navigator.pop(dialogContext, 'separate'),
                            child: Text(AirwayText.tr('Pay ${rupees(proposal['total_amount'])} online now', 'अभी ऑनलाइन ${rupees(proposal['total_amount'])} दें'))),
                        if (canCombine) FilledButton(onPressed: () => Navigator.pop(dialogContext, 'add_to_balance'), child: Text(AirwayText.tr('Add to final balance', 'अंतिम शेष में जोड़ें'))),
                      ],
                    ),
                  ).then((choice) { if (choice != null) respondToExtraWork(proposal, 'approve', paymentChoice: choice); }),
                    child: Text(AirwayText.tr('Approve', 'मंज़ूर करें'))),
                ]),
              ] else if (row['booking_status'] != 'cancelled' && proposal['status'] == 'approved' &&
                  proposal['payment_choice'] == 'separate' && proposal['payment_status'] == 'pending') ...[
              const SizedBox(height: 8),
              SizedBox(width: double.infinity, child: OutlinedButton.icon(
                onPressed: paying || _checking != null || paymentOnHold(order?['payments'], 'extra_work',
                    extraId: int.tryParse(proposal['id'].toString())) ? null : () => startExtraWorkPayment(proposal),
                icon: const Icon(Icons.payment_rounded, size: 17), label: Text(AirwayText.tr('Pay approved extra work', 'मंज़ूर अतिरिक्त काम का भुगतान करें')),
              )),
            ],
          ]),
        ),
    ]);
  }

  Future<void> startPayment({int? appointmentGroupId}) async {
    if (_busy) return;
    if (appointmentGroupId == null && order?['ready_for_advance'] == true && _holdEnded) {
      await loadOrder(showLoader: false);
      return;
    }
    Map<String, dynamic>? selectedGroup;
    if (appointmentGroupId != null) {
      for (final rawGroup in (order?['appointment_groups'] as List? ?? [])) {
        if (rawGroup is Map &&
            rawGroup['id']?.toString() == appointmentGroupId.toString()) {
          selectedGroup = Map<String, dynamic>.from(rawGroup);
          break;
        }
      }
    }
    final hasAppointmentGroups =
        (order?['appointment_groups'] as List? ?? []).isNotEmpty;
    final advanceReady = appointmentGroupId == null &&
        order?['ready_for_advance'] == true;
    final balanceReady = selectedGroup != null
        ? _canPayGroup(selectedGroup)
        : !hasAppointmentGroups && order?['ready_for_balance'] == true;
    final legacyReady = appointmentGroupId == null &&
        order?['ready_for_legacy_payment'] == true;
    if ((!advanceReady && !balanceReady && !legacyReady) || paying) return;
    final stage = selectedGroup != null
        ? 'balance'
        : advanceReady ? 'advance' : balanceReady ? 'balance' : 'legacy';
    final due = paise(selectedGroup != null ? selectedGroup['balance_due']
        : order?[advanceReady ? 'advance_due' : balanceReady ? 'balance_due' : 'legacy_payment_due']);
    final wallet = await reviewStage(stage, due, groupId: appointmentGroupId,
        cashAvailable: balanceReady && (selectedGroup ?? order)?['cash_available'] == true,
        appointment: selectedGroup?['group_number']?.toString());
    if (wallet == null || !mounted) return;
    if (advanceReady && _holdEnded) {
      setState(() => paying = false);
      await loadOrder(showLoader: false);
      return;
    }
    _currentPaymentStage = stage;
    try {
      final payment = await PaymentApi.createOrderForParent(
        widget.orderId,
        walletAmount: decimalAmount(wallet),
        expectedAmount: decimalAmount(due),
        stage: stage,
        appointmentGroupId: appointmentGroupId,
      );
      if (!mounted) return;
      if (payment['fully_paid_by_wallet'] == true || payment['already_paid'] == true) {
        setState(() => paying = false);
        await loadOrder();
        if (!mounted) return;
        final paidByWallet = payment['fully_paid_by_wallet'] == true;
        showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            icon: const PaymentCheck(),
            title: Text(AirwayText.tr('Payment successful', 'भुगतान सफल')),
            content: Text(
              paidByWallet
                  ? '${stageName(stage)} of ₹${decimalAmount(due)} paid from your AIRway wallet.'
                  : '${stageName(stage)} has already been paid.',
            ),
            actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: Text(AirwayText.tr('Done', 'हो गया')))],
          ),
        );
        return;
      }

      final key = payment['key_id']?.toString() ?? '';
      final gatewayOrderId = payment['order_id']?.toString() ?? '';
      if (key.isEmpty || gatewayOrderId.isEmpty) {
        throw Exception('Payment gateway order could not be initialized.');
      }
      razorpay.open({
        'key': key,
        'amount': payment['amount'],
        'currency': payment['currency'] ?? 'INR',
        'name': 'AIRway',
        'description': selectedGroup != null
            ? 'Appointment #' + selectedGroup['group_number'].toString() + ' balance'
            : 'Service order #' + widget.orderId.toString(),
        'order_id': gatewayOrderId,
        'theme': {'color': '#075B43'},
      });
    } catch (e) {
      if (mounted) {
        setState(() => paying = false);
        loadOrder(showLoader: false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AirwayText.tr('Could not start payment: $e', 'भुगतान शुरू नहीं हो सका: $e'))));
      }
    }
  }

  Future<void> onPaymentSuccess(PaymentSuccessResponse response) async {
    final orderId = response.orderId;
    final paymentId = response.paymentId;
    final signature = response.signature;
    if (orderId == null || paymentId == null || signature == null) {
      if (mounted) {
        setState(() {
          paying = false;
          _currentExtraWorkId = null;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AirwayText.tr('Payment could not be verified. Please check your order before retrying.', 'भुगतान वेरिफ़ाई नहीं हो सका। दोबारा कोशिश करने से पहले अपना ऑर्डर जाँचें।'))),
        );
        await loadOrder(showLoader: false);
      }
      return;
    }
    try {
      final extraWorkId = _currentExtraWorkId;
      final verification = await PaymentApi.verifyPayment(
        razorpayOrderId: orderId,
        razorpayPaymentId: paymentId,
        razorpaySignature: signature,
      );
      if (!mounted) return;
      setState(() {
        paying = false;
        _currentExtraWorkId = null;
      });
      await loadOrder(showLoader: false);
      if (!mounted) return;
      if (extraWorkId != null) {
        final extraPaid = verification['status']?.toString().toLowerCase() == 'paid';
        showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            icon: extraPaid ? const PaymentCheck() : const Icon(Icons.hourglass_top_rounded, color: sub, size: 44),
            title: Text(extraPaid ? 'Extra-work payment successful' : 'Extra-work payment not confirmed'),
            content: Text(extraPaid
                ? 'Your approved additional work payment has been verified.'
                : 'AIRway has not confirmed this payment as paid yet. Refresh the order before retrying.'),
            actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: Text(AirwayText.tr('Done', 'हो गया')))],
          ),
        );
        return;
      }

      // Razorpay's client callback only means the checkout flow returned.
      // The backend's verified PAID state is the only success condition.
      final paymentStatus = verification['status']?.toString().toLowerCase();
      final paid = paymentStatus == 'paid';
      final refunded = paymentStatus == 'refunded';
      final title = paid
          ? 'Payment successful'
          : refunded
              ? 'Payment reversal'
              : 'Payment not confirmed';
      final message = paid
          ? '${stageName(_currentPaymentStage)} verified. Your payment details are in this order.'
          : refunded
              ? 'This payment could not be applied. Check the reversal status in your payment history.'
              : 'Razorpay returned control, but AIRway has not confirmed this payment as paid. Do not pay again yet. Refresh your order or contact support if the status does not update.';

      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          icon: paid ? const PaymentCheck() : Icon(
            refunded ? Icons.currency_rupee_rounded : Icons.hourglass_top_rounded, color: sub, size: 48,
          ),
          title: Text(title),
          content: Text(message),
          actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: Text(AirwayText.tr('Done', 'हो गया')))],
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          paying = false;
          _currentExtraWorkId = null;
        });
        await loadOrder(showLoader: false);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AirwayText.tr('Payment unconfirmed. Check the status before paying again.', 'अभी भुगतान की पुष्टि नहीं हुई। दोबारा भुगतान से पहले स्थिति जाँचें।'))),
        );
      }
    }
  }

  void onPaymentError(PaymentFailureResponse response) {
    if (!mounted) return;
    setState(() {
      paying = false;
      _currentExtraWorkId = null;
    });
    loadOrder(showLoader: false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(AirwayText.tr('Payment not confirmed. If debited, check the order status before paying again.', 'भुगतान की पुष्टि नहीं हुई। राशि कटी है तो दोबारा भुगतान से पहले ऑर्डर की स्थिति देखें।'))),
    );
  }

  void onExternalWallet(ExternalWalletResponse response) {
    if (!mounted) return;
    setState(() {
      paying = false;
      _currentExtraWorkId = null;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(AirwayText.tr('External wallet selected: ${response.walletName ?? 'Wallet'}', 'बाहरी वॉलेट चुना गया: ${response.walletName ?? 'वॉलेट'}'))),
    );
  }


  Future<void> _repeatReminder(Map<String, dynamic> row) async {
    final t = AirwayText.tr;
    final id = int.tryParse(row['booking_id'].toString());
    if (id == null) return;
    final reminder = row['repeat_reminder'];
    final active = reminder is Map && reminder['state'] == 'waiting';
    final days = await showDialog<int>(context: context, builder: (ctx) => SimpleDialog(
      title: Text(t('Remind me to book again', 'फिर से बुक करने का रिमाइंडर')),
      children: [
        if (active) SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 0),
          child: Text(t('Cancel current reminder', 'मौजूदा रिमाइंडर हटाएँ'))),
        for (final day in [30, 60, 90]) SimpleDialogOption(onPressed: () => Navigator.pop(ctx, day),
          child: Text(t('In $day days', '$day दिन में'))),
      ],
    ));
    if (days == null || !mounted) return;
    try {
      await BookingApi.request('/api/v1/bookings/$id/repeat-reminder/',
        method: days == 0 ? 'DELETE' : 'POST', data: days == 0 ? null : {'days': days});
      if (!mounted) return;
      await loadOrder(showLoader: false);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(days == 0
        ? t('Reminder cancelled.', 'रिमाइंडर हटाया गया।')
        : t('One-time reminder saved. No booking created.', 'एक बार का रिमाइंडर सेव हुआ। बुकिंग नहीं हुई।'))));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  Future<void> _requestReplacement(Map<String, dynamic> row) async {
    final t = AirwayText.tr;
    final id = int.tryParse(row['booking_id'].toString());
    if (id == null) return;
    final confirmed = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: Text(t('Request replacement?', 'प्रोफ़ेशनल बदलने का अनुरोध?')),
      content: Text(t('AIRway will review your request. Your existing booking and payment stay unchanged.', 'AIRway अनुरोध की समीक्षा करेगा। बुकिंग और भुगतान नहीं बदलेंगे।')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t('Back', 'वापस'))),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(t('Send request', 'अनुरोध भेजें'))),
      ],
    ));
    if (confirmed != true || !mounted) return;
    try {
      await BookingApi.request('/api/v1/bookings/$id/replacement/',
          method: 'POST', data: {'reason': 'professional_unavailable'});
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t('Request sent to AIRway.', 'अनुरोध AIRway को भेजा गया।'))));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  Future<void> raiseDispute(Map<String, dynamic> row, {bool isNoShow = false}) async {
    final bookingId = int.tryParse(row['booking_id']?.toString() ?? '');
    if (bookingId == null) return;
    final payload = await describeIssue(context, row, isNoShow);
    if (payload == null || !mounted) return;
    final evidencePhoto = payload.photo;
    try {
      final dispute = await BookingApi.createDispute(
        bookingId: bookingId,
        category: payload.category,
        description: payload.description,
        requestedOutcome: payload.outcome,
      );
      var message = 'Your report has been sent to AIRway support.';
      if (evidencePhoto != null) {
        try {
          await BookingApi.uploadDisputeEvidence(
            disputeId: int.parse(dispute['id'].toString()),
            photo: evidencePhoto,
          );
        } catch (uploadError) {
          message = 'Report submitted, but the evidence photo could not be uploaded: $uploadError';
        }
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
      await loadDisputes(force: true);
      await loadOrder(showLoader: false);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not submit report: $e')),
      );
    }
  }

  Future<void> loadDisputes({bool force = false}) async {
    if (_disputesLoaded && !force) return;
    try {
      final result = await BookingApi.getDisputes();
      if (!mounted) return;
      setState(() { disputes = result; _disputesLoaded = true; });
    } catch (_) {
      // Order details remain usable if support history is temporarily unavailable.
    }
  }

  Widget disputeSection(Map<String, dynamic> row) {
    final bookingId = int.tryParse(row['booking_id']?.toString() ?? '');
    if (bookingId == null) return const SizedBox.shrink();
    final items = disputes.where((item) =>
        int.tryParse(item['booking_id']?.toString() ?? '') == bookingId).toList();
    if (items.isEmpty) return const SizedBox.shrink();
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: pale,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: line),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.support_agent_rounded, color: accent, size: 17),
          SizedBox(width: 7),
          Expanded(child: Text(AirwayText.tr('Your AIRway support reports', 'आपकी AIRway सहायता रिपोर्टें'), style: CustomerUi.title)),
        ]),
        const SizedBox(height: 8),
        for (final item in items) ...[
          Row(children: [
            Expanded(child: Text(
              (item['category']?.toString() ?? 'other').replaceAll('_', ' '),
              style: const TextStyle(fontWeight: FontWeight.w700, color: ink, fontSize: 12),
            )),
            Text(
              (item['status']?.toString() ?? 'open').replaceAll('_', ' ').toUpperCase(),
              style: const TextStyle(fontWeight: FontWeight.w800, color: accent, fontSize: 10),
            ),
          ]),
          if ((item['resolution_note']?.toString() ?? '').isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(item['resolution_note'].toString(), style: const TextStyle(color: sub, fontSize: 12)),
          ],
          for (final event in (item['status_history'] as List? ?? const []).whereType<Map>())
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '${(event['to_status']?.toString() ?? '').replaceAll('_', ' ').toUpperCase()}${(event['note']?.toString() ?? '').isNotEmpty ? ' — ${event['note']}' : ''}',
                style: const TextStyle(color: sub, fontSize: 11),
              ),
            ),
          finalEvidenceCount(item),
          reworkProposalCard(item, row),
          if (items.last != item) const Divider(height: 14, color: line),
        ],
      ]),
    );
  }


  Widget reworkProposalCard(Map<String, dynamic> item, Map<String, dynamic> orderRow) {
    final proposal = item['rework_proposal'];
    if (proposal is! Map) return const SizedBox.shrink();
    final data = Map<String, dynamic>.from(proposal);
    final proposalId = int.tryParse(data['id']?.toString() ?? '');
    if (proposalId == null) return const SizedBox.shrink();
    final statusValue = data['status']?.toString() ?? '';
    final scheduled = data['scheduled_at']?.toString() ?? '';
    final pending = statusValue == 'pending_customer';
    final responding = _reworkResponding.contains(proposalId);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 9),
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: const Color(0xFFF2EEFF),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: const Color(0xFFDCD2FF)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.replay_circle_filled_rounded, color: accent, size: 17),
          SizedBox(width: 7),
          Expanded(child: Text(AirwayText.tr('No-charge service recovery', 'बिना शुल्क दोबारा सेवा'), style: TextStyle(fontWeight: FontWeight.w900, color: ink, fontSize: 12))),
        ]),
        const SizedBox(height: 5),
        Text('Professional: ${data['worker_name'] ?? 'AIRway Professional'}',
            style: const TextStyle(color: ink, fontSize: 12)),
        Text('Proposed visit: ${DateFormatForOrder.format(scheduled)}',
            style: const TextStyle(color: ink, fontSize: 12)),
        if (pending) ...[
          const SizedBox(height: 9),
          Text(AirwayText.tr('AIRway has proposed a free follow-up visit. Confirm the time to schedule it.', 'AIRway ने बिना शुल्क दोबारा विज़िट का प्रस्ताव दिया है। समय की पुष्टि करें।'),
              style: TextStyle(color: sub, fontSize: 11)),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: OutlinedButton(
              onPressed: responding ? null : () => _respondToRework(proposalId, int.tryParse(item['id']?.toString() ?? '') ?? 0, false),
              child: Text(AirwayText.tr('Decline', 'मना करें')),
            )),
            const SizedBox(width: 8),
            Expanded(child: FilledButton(
              style: FilledButton.styleFrom(backgroundColor: accent),
              onPressed: responding ? null : () => _respondToRework(proposalId, int.tryParse(item['id']?.toString() ?? '') ?? 0, true),
              child: responding
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : Text(AirwayText.tr('Accept visit', 'विज़िट स्वीकार करें')),
            )),
          ]),
        ] else ...[
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Text(
              statusValue == 'accepted'
                  ? 'Confirmed • No payment required'
                  : statusValue == 'declined'
                      ? 'You declined this proposed visit'
                      : 'This proposal is no longer active',
              style: const TextStyle(color: sub, fontSize: 11, fontWeight: FontWeight.w700),
            ),
          ),
          if (statusValue == 'accepted' && data['followup_booking_id'] != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () async {
                  final bookingId = int.tryParse(data['followup_booking_id'].toString());
                  if (bookingId == null) return;
                  await Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => BookingTrackingScreen(
                        bookingId: bookingId,
                        serviceTitle: (orderRow['service'] is Map
                            ? orderRow['service']['service_title']?.toString()
                            : null) ?? 'AIRway Service',
                        initialStatus: data['followup_status']?.toString() ?? 'assigned',
                      ),
                    ),
                  );
                  if (mounted) await loadOrder(showLoader: false);
                },
                icon: const Icon(Icons.location_on_outlined, size: 16),
                label: Text(AirwayText.tr('Track recovery visit', 'दोबारा विज़िट की स्थिति देखें')),
              ),
            ),
        ],
      ]),
    );
  }

  Future<void> _respondToRework(int proposalId, int disputeId, bool accept) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(accept ? 'Accept recovery visit?' : 'Decline recovery visit?'),
        content: Text(accept
            ? 'Confirm this proposed time. AIRway will schedule the follow-up visit at no extra charge.'
            : 'Are you sure you want to decline this proposed visit?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: Text(AirwayText.tr('Back', 'वापस'))),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(accept ? 'Confirm visit' : 'Decline visit'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _reworkResponding.add(proposalId));
    try {
      await BookingApi.respondToRework(disputeId: disputeId, accept: accept);
      await loadDisputes(force: true);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(accept
            ? 'Your no-charge recovery visit is confirmed.'
            : 'The proposed recovery visit was declined.'),
      ));
    } catch (e) {
      await loadDisputes(force: true);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not update the recovery visit: $e')),
      );
    } finally {
      if (mounted) setState(() => _reworkResponding.remove(proposalId));
    }
  }

  Widget finalEvidenceCount(Map<String, dynamic> item) {
    final files = item['evidence_files'] as List? ?? const [];
    if (files.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text('${files.length} evidence photo(s) attached', style: const TextStyle(color: sub, fontSize: 11)),
    );
  }

  String? _availabilitySlot(Map<String, dynamic> row) =>
      row['cancellation_policy']?['fee_waived'] == true ? row['scheduled_at']?.toString() : null;

  Future<void> cancelService(Map<String, dynamic> row) async {
    final bookingId = int.tryParse(row['booking_id']?.toString() ?? '');
    if (bookingId == null || row['can_cancel'] != true) return;
    final cancellationPolicy = row['cancellation_policy'] is Map
        ? Map<String, dynamic>.from(row['cancellation_policy'] as Map) : <String, dynamic>{};
    final cancellationReason = await reviewCancellation(context, [row], group: false);
    if (cancellationReason == null || !mounted) return;
    try {
      await BookingApi.cancelBooking(
        bookingId,
        availabilitySlot: _availabilitySlot(row),
        reviewedRefunds: {bookingId.toString(): cancellationPolicy['estimate']},
        reason: cancellationReason.isEmpty ? 'Cancelled by customer' : cancellationReason,
      );
      if (!mounted) return;
      await loadOrder(showLoader: false);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(cancellationPolicy['same_service_day'] == true && paise(cancellationPolicy['estimate']?['fee']) > 0
          ? AirwayText.tr('Service cancelled. Your advance is non-refundable.', 'सेवा रद्द हुई। अग्रिम वापस नहीं मिलेगा।')
          : AirwayText.tr('Service cancelled. Any eligible refund will be updated here.', 'सेवा रद्द हो गई। लागू रिफंड की जानकारी यहाँ अपडेट होगी।'))),
      );
    } catch (e) {
      if (!mounted) return;
      await loadOrder(showLoader: false);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Could not cancel this service: $e', 'सेवा रद्द नहीं हो सकी: $e'))),
      );
    }
  }

  Future<void> rescheduleService(Map<String, dynamic> row) async {
    if (_rescheduling) return;
    final bookingId = int.tryParse(row['booking_id']?.toString() ?? '');
    final service = row['service'] is Map
        ? Map<String, dynamic>.from(row['service'] as Map)
        : <String, dynamic>{};
    final serviceId = int.tryParse(service['service_id']?.toString() ?? '');
    final addressId = int.tryParse(order?['address_id']?.toString() ?? '');
    final scheduledAt = DateTime.tryParse(row['scheduled_at']?.toString() ?? '');
    if (bookingId == null || serviceId == null || addressId == null || scheduledAt == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Rescheduling details are unavailable. Please refresh the order.', 'रीशेड्यूल की जानकारी उपलब्ध नहीं है। ऑर्डर रीफ़्रेश करें।'))),
      );
      return;
    }

    final categoryAnswers = service['category_answers'] is Map
        ? Map<String, dynamic>.from(service['category_answers'] as Map)
        : <String, dynamic>{};
    final dropAt = DateTime.tryParse(row['drop_scheduled_at']?.toString() ?? '');
    final result = await Navigator.of(context).push<BookingScheduleResult>(
      MaterialPageRoute(
        builder: (_) => BookingScheduleScreen(
          serviceId: serviceId,
          serviceTitle: _serviceName(row),
          addressId: addressId,
          variantId: int.tryParse(service['variant_id']?.toString() ?? ''),
          quantity: int.tryParse(row['quantity']?.toString() ?? '1') ?? 1,
          bookingMode: row['booking_mode']?.toString() ?? 'scheduled',
          categoryAnswers: categoryAnswers,
          excludeBookingId: bookingId,
          initialDate: scheduledAt.toLocal(),
          initialTime: TimeOfDay.fromDateTime(scheduledAt.toLocal()),
          initialDropTime: dropAt == null ? null : TimeOfDay.fromDateTime(dropAt.toLocal()),
        ),
      ),
    );
    if (result == null || !mounted) return;

    final shared = (order?['scheduling'] as Map?)?['mode'] == 'same_appointment';
    final confirmed = await reviewSchedule(context,
      service: _serviceName(row), shared: shared, before: scheduledAt,
      after: result.scheduledAt, drop: result.dropScheduledAt,
    );
    if (confirmed != true || !mounted) return;
    setState(() => _rescheduling = true);
    try {
      await BookingApi.rescheduleBooking(
        bookingId: bookingId,
        availabilitySlot: _availabilitySlot(row),
        scheduledAt: result.scheduledAt,
        dropScheduledAt: result.dropScheduledAt,
      );
      await loadOrder(showLoader: false);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Booking time updated successfully.', 'बुकिंग का समय सफलतापूर्वक बदल गया।'))),
      );
    } catch (e) {
      if (!mounted) return;
      await loadOrder(showLoader: false);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Could not reschedule: $e', 'समय नहीं बदला जा सका: $e'))),
      );
    } finally {
      if (mounted) setState(() => _rescheduling = false);
    }
  }

  Future<void> trackService(Map<String, dynamic> row) async {
    final bookingId = int.tryParse(row['booking_id']?.toString() ?? '');
    if (bookingId == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => BookingTrackingScreen(
          bookingId: bookingId,
          serviceTitle: (row['service'] is Map
                  ? row['service']['service_title']
                  : null)?.toString() ??
              'AIRway Service',
          initialStatus: row['booking_status']?.toString() ?? 'pending',
        ),
      ),
    );
    if (mounted) await loadOrder(showLoader: false);
  }

  Future<void> cancelAppointmentGroup(
    int groupId,
    List<Map<String, dynamic>> groupRows,
  ) async {
    final result = await reviewCancellation(context, groupRows, group: true);
    if (result == null || !mounted) return;
    try {
      await BookingApi.cancelAppointmentGroup(groupId, availabilitySlot: _availabilitySlot(groupRows.first),
          reviewedRefunds: {
        for (final row in groupRows)
          if (row['booking_status'] != 'cancelled')
            row['booking_id'].toString(): row['cancellation_policy']?['estimate'],
      });
      await loadOrder(showLoader: false);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr(
          'Appointment cancelled. Other appointments were not changed.',
          'अपॉइंटमेंट रद्द हो गया। दूसरे अपॉइंटमेंट नहीं बदले गए।',
        ))),
      );
    } catch (e) {
      if (!mounted) return;
      await loadOrder(showLoader: false);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr(
          'Could not cancel this appointment: $e',
          'अपॉइंटमेंट रद्द नहीं हो सका: $e',
        ))),
      );
    }
  }

  String statusLabel(String value) {
    final t = AirwayText.tr;
    return switch (value) {
      'pending' => order?['checkout_expired'] == true ? t('Expired', 'समय समाप्त')
          : order?['is_staged_payment'] == true && order?['advance_paid'] != true
              ? t('Payment pending', 'भुगतान बाकी') : t('Finding a professional', 'प्रोफ़ेशनल की तलाश'),
      'confirmed' => t('Confirmed', 'पुष्टि हुई'),
      'assigned' => t('Professional assigned', 'प्रोफ़ेशनल मिला'),
      'in_progress' => t('In progress', 'काम जारी है'),
      'completed' => t('Completed', 'पूरा हुआ'),
      'expired' => t('Expired', 'समय समाप्त'),
      'visit_review' => t('Under review', 'समीक्षा जारी है'),
      'cancelled' => t('Cancelled', 'रद्द'),
      'disputed' => t('Under review', 'समीक्षा जारी है'),
      _ => value.replaceAll('_', ' '),
    };
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: CustomerUi.soft,
    appBar: CustomerUi.bar(
      AirwayText.tr('Order #${widget.orderId}', 'ऑर्डर #${widget.orderId}'),
      actions: [
        if (!loading && error == null && order != null)
          IconButton(
            tooltip: AirwayText.tr('Booking enquiry', 'बुकिंग में मदद'),
            icon: const Icon(Icons.support_agent_rounded, size: 22),
            onPressed: _busy ? null : () => showBookingEnquiry(context, widget.orderId),
          ),
        IconButton(
          tooltip: AirwayText.tr('Refresh order', 'ऑर्डर रीफ़्रेश करें'),
          onPressed: loading || _busy ? null : () => loadOrder(),
          icon: const Icon(Icons.refresh_rounded, size: 21),
        ),
      ],
    ),
    body: SafeArea(top: false, child: CustomerUi.frame(
      loading ? const AirSkeleton()
        : error != null ? ListView(children: [
            CustomerMessage(
              icon: Icons.cloud_off_outlined,
              title: AirwayText.tr('Could not load order', 'ऑर्डर लोड नहीं हुआ'),
              detail: error!,
              action: AirwayText.tr('Retry', 'फिर कोशिश करें'), onPressed: () => loadOrder(),
            ),
          ])
        : orderBody(),
    )),
  );

  Future<void> cancelRecurringPlan(int planId) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(AirwayText.tr('Cancel recurring plan?', 'बार-बार आने वाला प्लान रद्द करें?')),
        content: Text(AirwayText.tr(
          'All undelivered visits will be cancelled. Any unused prepaid amount will be sent for refund processing. Completed visits will not be refunded.',
          'सभी डिलीवर न हुई विज़िट रद्द होंगी। बिना उपयोग की गई प्रीपेड राशि रिफंड के लिए भेजी जाएगी। पूरी हो चुकी विज़िट का रिफंड नहीं होगा।',
        )),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(AirwayText.tr('Keep plan', 'प्लान जारी रखें')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(AirwayText.tr('Cancel plan', 'प्लान रद्द करें')),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await BookingApi.cancelRecurringPlan(planId);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Recurring plan cancelled. Unused prepaid visits are being refunded.', 'प्लान रद्द हो गया। बिना उपयोग की गई प्रीपेड विज़िट का रिफंड किया जा रहा है।'))),
      );
      await loadOrder(showLoader: false);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    }
  }

  Future<void> rescheduleRecurringVisit(Map<String, dynamic> visit) async {
    final visitId = visit['id'] as int?;
    if (visitId == null) return;
    final current = DateTime.tryParse(visit['scheduled_at']?.toString() ?? '')?.toLocal()
        ?? DateTime.now().add(const Duration(days: 1));
    final today = DateTime.now();
    final initialDate = current.isBefore(DateTime(today.year, today.month, today.day))
        ? today
        : current;
    final date = await showDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: today,
      lastDate: today.add(const Duration(days: 180)),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(current),
    );
    if (time == null || !mounted) return;
    final selected = DateTime(date.year, date.month, date.day, time.hour, time.minute);
    if (selected.isBefore(DateTime.now())) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Choose a future date and time.', 'भविष्य की तारीख और समय चुनें।'))),
      );
      return;
    }
    if (selected.isAtSameMomentAs(current)) return;
    try {
      await BookingApi.rescheduleRecurringVisit(
        visitId: visitId,
        scheduledAt: selected,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Visit rescheduled successfully.', 'विज़िट का समय सफलतापूर्वक बदला गया।'))),
      );
      await loadOrder(showLoader: false);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    }
  }

  Widget recurringWashSection(Map<String, dynamic> plan) {
    final visits = (plan['visits'] as List? ?? [])
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
    final refunds = (plan['refunds'] as List? ?? [])
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
    String label(String value) {
      switch (value) {
        case 'pending_setup': return 'Schedule setup pending';
        case 'booked': return 'Visit booked';
        case 'in_progress': return 'In progress';
        case 'completed': return 'Completed';
        case 'cancelled': return 'Cancelled';
        case 'skipped': return 'Skipped';
        default: return value.replaceAll('_', ' ');
      }
    }
    String dateLabel(dynamic raw) {
      final parsed = DateTime.tryParse(raw?.toString() ?? '')?.toLocal();
      if (parsed == null) return 'Schedule to be confirmed';
      const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
      final hour = parsed.hour % 12 == 0 ? 12 : parsed.hour % 12;
      final minute = parsed.minute.toString().padLeft(2, '0');
      final period = parsed.hour >= 12 ? 'PM' : 'AM';
      return '${parsed.day} ${months[parsed.month - 1]} ${parsed.year} • $hour:$minute $period';
    }
    return Container(
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(AirwayText.tr('Recurring Car Wash', 'नियमित कार वॉश'), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900, color: ink)),
          const SizedBox(height: 5),
          Text(
            '${plan['frequency'] ?? 'Scheduled'} • ${plan['duration_days'] ?? ''} days • ${plan['vehicle_quantity'] ?? 1} vehicle(s)',
            style: const TextStyle(color: sub, fontSize: 13),
          ),
          const SizedBox(height: 4),
          Text(AirwayText.tr('Plan status: ${label(plan['status']?.toString() ?? '')}', 'प्लान की स्थिति: ${label(plan['status']?.toString() ?? '')}'), style: const TextStyle(color: sub, fontSize: 13)),
          for (final refund in refunds)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Text(
                'Unused balance refund ₹${amount(refund['amount']).toStringAsFixed(2)} • ${label(refund['status']?.toString() ?? '')}',
                style: TextStyle(
                  color: refund['status'] == 'processed' ? const Color(0xFF16834A) : sub,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          const SizedBox(height: 10),
          for (final visit in visits)
            Padding(
              padding: const EdgeInsets.only(top: 9),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 30,
                    height: 30,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: pale, borderRadius: BorderRadius.circular(9)),
                    child: Text('${visit['visit_number'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w900, color: accent)),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(dateLabel(visit['scheduled_at']), style: const TextStyle(fontWeight: FontWeight.w800, color: ink)),
                        const SizedBox(height: 2),
                        Text(label(visit['status']?.toString() ?? ''), style: const TextStyle(color: sub, fontSize: 12)),
                        if (visit['can_reschedule'] == true)
                          TextButton.icon(
                            onPressed: () => rescheduleRecurringVisit(visit),
                            icon: const Icon(Icons.edit_calendar_outlined, size: 15),
                            label: Text(AirwayText.tr('Reschedule', 'समय बदलें')),
                            style: TextButton.styleFrom(
                              padding: EdgeInsets.zero,
                              minimumSize: const Size(0, 28),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              alignment: Alignment.centerLeft,
                            ),
                          ),
                        if (visit['booking_id'] is int)
                          TextButton.icon(
                            onPressed: () => Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => BookingTrackingScreen(
                                  bookingId: visit['booking_id'] as int,
                                  serviceTitle: plan['service_title']?.toString() ?? 'Car Wash',
                                  initialStatus: visit['booking_status']?.toString() ?? 'pending',
                                ),
                              ),
                            ),
                            icon: const Icon(Icons.location_searching_rounded, size: 15),
                            label: Text(AirwayText.tr('Track visit', 'विज़िट ट्रैक करें')),
                            style: TextButton.styleFrom(
                              padding: EdgeInsets.zero,
                              minimumSize: const Size(0, 28),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              alignment: Alignment.centerLeft,
                            ),
                          ),
                      ],
                    ),
                  ),
                  Text('₹${amount(visit['prepaid_amount']).toStringAsFixed(2)}', style: const TextStyle(fontWeight: FontWeight.w700, color: ink)),
                ],
              ),
            ),
          if (visits.isEmpty)
            Text(AirwayText.tr('Your visit schedule is being prepared.', 'आपका विज़िट शेड्यूल तैयार किया जा रहा है।'), style: TextStyle(color: sub)),
          if (plan['can_cancel'] == true) ...[
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => cancelRecurringPlan(plan['id'] as int),
                style: TextButton.styleFrom(foregroundColor: Colors.red.shade700),
                child: Text(AirwayText.tr('Cancel recurring plan', 'नियमित प्लान रद्द करें')),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _checkPayment(int id) async {
    if (paying || _checking != null) return;
    setState(() => _checking = id);
    final t = AirwayText.tr;
    String? status;
    try {
      final result = await PaymentApi.checkPayment(id);
      status = result['state']?.toString();
    } catch (_) {
      // The request may have reached AIRway. Always refresh the server record.
    }
    if (!mounted) return;
    await loadOrder(showLoader: false);
    if (!mounted) return;
    setState(() => _checking = null);
    final message = switch (status) {
      'paid' => t('Payment confirmed.', 'भुगतान की पुष्टि हो गई।'),
      'refunded' => t('Check the reversal in your payment history.', 'भुगतान इतिहास में वापसी देखें।'),
      'not_captured' => t('No payment confirmed yet. If debited, wait before retrying.',
          'अभी पुष्टि नहीं हुई। अगर पैसे कट गए हैं तो दोबारा भुगतान करने से पहले रुकें।'),
      _ => t('Payment still unconfirmed. Please do not pay again.',
          'अभी पुष्टि नहीं हुई है। दोबारा भुगतान न करें।'),
    };
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _recordChoice(String path, Map<String, dynamic> data, String success) async {
    var saved = false;
    try {
      await BookingApi.request(path, method: 'POST', data: data);
      saved = true;
    } catch (_) {
      // The slot may have changed while the customer was reviewing it.
    }
    if (!mounted) return;
    await loadOrder(showLoader: false);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(saved ? success :
        AirwayText.tr('Could not confirm. Check the latest status and try again.',
            'पुष्टि नहीं हुई। मौजूदा स्थिति देखें और फिर कोशिश करें।'))));
  }

  void _confirmReceipt(Map<String, dynamic> refund) {
    final t = AirwayText.tr;
    final id = int.tryParse('${refund['id']}');
    if (id == null || _busy) return;
    _edit(() async {
      final amount = rupees(refund['gateway_amount']);
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(t('Received $amount?', 'क्या $amount मिल गए?')),
          content: Text(t('Check the account you paid from first. This only records your confirmation.',
              'पहले वह खाता जाँचें जिससे भुगतान किया था। यहाँ सिर्फ़ आपकी पुष्टि दर्ज होगी।')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog, false),
              child: Text(t('Not yet', 'अभी नहीं'))),
            FilledButton(onPressed: () => Navigator.pop(dialog, true),
              child: Text(t('Yes, received', 'हाँ, मिल गए'))),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
      await _recordChoice('/api/v1/payments/refunds/$id/received/', {'received': true},
          t('Receipt confirmed by you.', 'आपकी पुष्टि दर्ज हो गई है।'));
    });
  }

  void _refundHelp() => showBookingEnquiry(context, widget.orderId);

  Future<void> _requestHelp(int id) async {
    if (_requestingHelp.contains(id)) return;
    setState(() => _requestingHelp.add(id));
    var sent = false;
    try {
      await BookingApi.request('/api/v1/bookings/$id/matching-help/', method: 'POST');
      sent = true;
    } catch (_) {
      // Matching may have completed while the request was in flight.
    }
    if (!mounted) return;
    await loadOrder(showLoader: false);
    if (!mounted) return;
    setState(() => _requestingHelp.remove(id));
    if (!sent) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AirwayText.tr(
          'Request unconfirmed. Check the latest service status.',
          'अनुरोध की पुष्टि नहीं हुई। सेवा की मौजूदा स्थिति देखें।'))));
    }
  }

  Widget _notice(IconData icon, String title, String detail, {
    String? action, VoidCallback? onTap, bool busy = false,
  }) => Container(
    width: double.infinity,
    padding: const EdgeInsets.fromLTRB(12, 11, 12, 10),
    margin: const EdgeInsets.symmetric(vertical: 7),
    decoration: BoxDecoration(color: const Color(0xFFFFF6E8), borderRadius: BorderRadius.circular(14)),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(icon, size: 19, color: BillTone.now),
      const SizedBox(width: 9),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: const TextStyle(color: ink, fontSize: 13, fontWeight: FontWeight.w800)),
        const SizedBox(height: 3),
        Text(detail, style: const TextStyle(color: ink, fontSize: 12, height: 1.4)),
        if (action != null)
          TextButton.icon(
            style: TextButton.styleFrom(foregroundColor: accent, padding: EdgeInsets.zero,
                alignment: Alignment.centerLeft),
            onPressed: busy ? null : onTap,
            icon: busy
                ? const SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.arrow_forward_rounded, size: 16),
            label: Text(action),
          ),
      ])),
    ]),
  );

  Widget _paymentNotice(Map<String, dynamic> p) {
    final t = AirwayText.tr;
    final id = int.tryParse(p['id'].toString());
    final label = switch (p['stage']) {
      'advance' => t('Advance', 'अग्रिम'),
      'balance' => t('Balance', 'शेष राशि'),
      'extra_work' => t('Extra work', 'अतिरिक्त काम'),
      _ => t('Payment', 'भुगतान'),
    };
    final detail = switch (p['check_state']) {
      'review' => t('This payment needs review. Contact support with your order number. Do not pay again.',
          'भुगतान की जाँच ज़रूरी है। ऑर्डर नंबर के साथ सहायता लें। दोबारा भुगतान न करें।'),
      'unavailable' => t('Could not reach the payment provider. Check again later before paying.',
          'भुगतान सेवा से संपर्क नहीं हुआ। भुगतान से पहले कुछ देर बाद फिर जाँचें।'),
      'checking' || 'processing' => t('Awaiting confirmation. Do not pay again.',
          'पुष्टि का इंतज़ार है। दोबारा भुगतान न करें।'),
      _ => t('Already paid? Check your online payment here. This will not charge you.',
          'पैसे कट गए? यहाँ ऑनलाइन भुगतान की स्थिति जाँचें। इससे पैसे नहीं कटेंगे।'),
    };
    return _notice(Icons.receipt_long_outlined, '$label · ${rupees(p['online_amount'])} · #$id', detail,
        action: p['can_check'] == true ? t('Check payment', 'भुगतान जाँचें') : null,
        onTap: id == null || paying || _checking != null ? null : () => _checkPayment(id),
        busy: id != null && _checking == id);
  }

  String _rowStatus(Map<String, dynamic> row, String status) => statusLabel(
      row['service_expired'] == true ? 'expired' : row['visit_overdue'] == true ? 'visit_review' : status);

  Widget _followUpNotice(Map<String, dynamic> row, {bool overview = false}) {
    final t = AirwayText.tr;
    final id = int.tryParse(row['booking_id'].toString());
    final state = row['follow_up'];
    if (state == 'checking_refund' || state == 'refund_review') {
      return _notice(Icons.currency_rupee_rounded,
          state == 'refund_review' ? t('Refund under review', 'रिफ़ंड की समीक्षा जारी है')
              : t('Checking refund eligibility', 'रिफ़ंड की पात्रता जाँची जा रही है'),
          row['service_expired'] == true
              ? t('No fee for this expired visit. Check Bill for refund updates.',
                  'इस विज़िट पर कोई शुल्क नहीं है। रिफ़ंड की जानकारी बिल में देखें।')
              : t('Your cancellation is saved. Any refund will appear in payment history.',
              'सेवा रद्द हो गई है। रिफ़ंड मिलने पर भुगतान इतिहास में दिखेगा।'));
    }
    if (state == 'visit_review' || row['visit_overdue'] == true) {
      return _notice(Icons.support_agent_rounded, _serviceName(row),
          t('AIRway will check why this visit hasn’t started. No new payment is needed.',
              'AIRway जाँच करेगा कि विज़िट शुरू क्यों नहीं हुई। अभी कोई और भुगतान नहीं करना है।'));
    }
    if (state == 'slot_passed') {
      return _notice(Icons.event_busy_outlined, _serviceName(row),
          t('This time has passed. We’re checking the booking and your advance.',
              'यह समय निकल गया है। आपकी बुकिंग और अग्रिम भुगतान की जाँच जारी है।'));
    }
    if (state != 'no_match' && state != 'help_requested') return const SizedBox.shrink();
    final helped = state == 'help_requested';
    final reschedule = row['can_reschedule'] == true;
    final canCancel = row['can_cancel'] == true && row['cancellation_policy']?['fee_waived'] == true;
    final groupId = int.tryParse('${row['appointment_group_id']}');
    final members = groupId == null ? [row] : moneyRows(order?['items']).where((line) =>
        line['appointment_group_id'] == groupId && line['booking_status'] != 'cancelled').toList();
    final wholeVisit = groupId != null && members.length > 1;
    final freeVisit = canCancel && members.isNotEmpty && members.every((line) =>
        line['can_cancel'] == true && line['cancellation_policy']?['fee_waived'] == true);
    final amounts = members.map((line) => parsePaise(line['cancellation_policy']?['estimate']?['amount'])).toList();
    final total = amounts.every((v) => v != null) ? amounts.fold<int>(0, (sum, v) => sum + v!) : 0;
    final waiting = row['waiting_confirmed'] == true;
    final label = wholeVisit ? t('${members.length} services', '${members.length} सेवाएँ') : _serviceName(row);
    final time = moneyDate(row['scheduled_at']);
    final cancelLabel = total > 0
        ? t('Cancel & get ₹${decimalAmount(total)} back', 'रद्द करें और ₹${decimalAmount(total)} वापस पाएँ')
        : t('Cancel without fee', 'बिना शुल्क रद्द करें');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: CustomerPanel(child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Icon(waiting ? Icons.schedule_rounded : Icons.event_available_outlined,
                color: waiting ? accent : CustomerUi.amber, size: 18),
            const SizedBox(width: 8),
            Expanded(child: Text(waiting ? t('Still looking for a professional', 'प्रोफ़ेशनल की तलाश जारी है')
                : t('No professional confirmed yet', 'अभी किसी प्रोफ़ेशनल ने पुष्टि नहीं की'),
                style: CustomerUi.title)),
          ]),
          const SizedBox(height: 5),
          Text('$label · $time', style: CustomerUi.detail),
          if (helped) Text(t('Help requested', 'सहायता माँगी गई है'), style: CustomerUi.action),
          if (overview) ...[
            const SizedBox(height: 8),
            Text(freeVisit && total > 0
                ? t('If no one confirms by your visit time, we’ll automatically cancel this visit and refund ₹${decimalAmount(total)}.',
                    'तय समय तक पुष्टि न हुई तो यह विज़िट अपने आप रद्द होगी और ₹${decimalAmount(total)} वापस करने की प्रक्रिया शुरू होगी।')
                : t('We’ll keep looking until your visit time.', 'तय समय तक तलाश जारी रहेगी।'),
                style: CustomerUi.detail.copyWith(color: CustomerUi.ink)),
            const SizedBox(height: 10),
            if (reschedule)
              FilledButton.icon(style: CustomerUi.primary, icon: const Icon(Icons.edit_calendar_outlined, size: 18),
                onPressed: _busy || _rescheduling ? null : () => _edit(() => rescheduleService(row)),
                label: Text(t('Reschedule for free', 'मुफ़्त में समय बदलें'))),
            if (freeVisit)
              OutlinedButton(onPressed: _busy ? null : () => _edit(() => wholeVisit
                  ? cancelAppointmentGroup(groupId, members) : cancelService(row)),
                child: Text(cancelLabel, textAlign: TextAlign.center)),
          ],
          Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 6, children: [
            if (overview && !waiting)
              TextButton(onPressed: id == null || _busy ? null : () => _edit(() => _recordChoice(
                  '/api/v1/bookings/$id/continue-waiting/', {'scheduled_at': row['scheduled_at']},
                  t('We’ll keep looking until $time.', '$time तक तलाश जारी रहेगी।'))),
                child: Text(t('Continue waiting', 'इंतज़ार जारी रखें'))),
            if (!helped)
              TextButton(onPressed: id == null || _busy || _requestingHelp.contains(id) ? null : () => _requestHelp(id),
                child: Text(t('Ask for help', 'सहायता माँगें'), style: CustomerUi.detail)),
          ]),
        ],
      )),
    );
  }

  bool get _awaitingAdvance => order?['is_staged_payment'] == true && order?['advance_paid'] != true;

  bool get _holdEnded {
    final expiry = DateTime.tryParse(order?['checkout_expires_at']?.toString() ?? '');
    return order?['checkout_expired'] == true ||
        (expiry != null && !expiry.isAfter(DateTime.now()));
  }

  bool _canPayGroup(Map<String, dynamic> group) {
    final id = int.tryParse(group['id'].toString());
    return id != null && order?['status'] != 'cancelled' && group['ready_for_balance'] == true &&
        group['cash_review_pending'] != true && group['payment_check_pending'] != true &&
        group['balance_paid'] != true && group['status'] != 'cancelled' &&
        paise(group['balance_due']) > 0 &&
        !paymentOnHold(order?['payments'], 'balance', groupId: id);
  }

  Future<void> _bookServiceAgain(Map<String, dynamic> row, {bool sameProfessional = false}) async {
    final snapshot = row['service'];
    if (snapshot is! Map) return;
    final serviceId = int.tryParse(snapshot['service_id']?.toString() ?? '');
    if (serviceId == null) return;
    final oldAnswers = snapshot['category_answers'];
    final answers = <String, dynamic>{};
    if (oldAnswers is Map) {
      for (final entry in oldAnswers.entries) {
        final key = entry.key.toString();
        // Never reuse private attachments, notes or a previous preference.
        if (!key.startsWith('_airway_')) answers[key] = entry.value;
      }
    }
    if (sameProfessional) {
      answers['_airway_repeat_booking_id'] = row['booking_id'];
    }
    await Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) =>
        ServiceDetailScreen(serviceId: serviceId, initialAnswers: answers,
          addressId: int.tryParse(order?['address_id']?.toString() ?? ''))));
  }

  String _serviceName(Map<String, dynamic> row) =>
      row['service']?['service_title']?.toString() ?? AirwayText.tr('Service', 'सेवा');

  List<Widget> _codes(List<Map<String, dynamic>> rows) {
    final t = AirwayText.tr;
    final seen = <String>{};
    final cards = <Widget>[];
    for (final row in rows) {
      final status = row['booking_status'];
      final id = int.tryParse(row['booking_id'].toString());
      final start = status == 'assigned' || status == 'confirmed';
      final data = start ? row['service_start_otp']
          : status == 'in_progress' ? row['completion_otp'] : null;
      if (id == null || data is! Map) continue;
      final group = row['appointment_group_id'];
      if (start && group != null && !seen.add(group.toString())) continue;
      final members = group == null ? [row] : rows.where((item) =>
          item['appointment_group_id'] == group && item['booking_status'] != 'cancelled').toList();
      final ready = members.every((item) => item['service_start_otp'] is Map);
      final number = row['appointment_group_number'] ?? group;
      final label = start && members.length > 1
          ? t('Appointment $number · ${members.map(_serviceName).join(', ')}',
              'अपॉइंटमेंट $number · ${members.map(_serviceName).join(', ')}')
          : '${_serviceName(row)} · #$id';
      if (start && !ready) {
        cards.add(_notice(Icons.groups_outlined, label,
            t('The start code will be available when all professionals arrive.',
                'सभी प्रोफ़ेशनल के पहुँचने पर शुरुआती कोड मिलेगा।'),
            action: t('Refresh', 'रीफ़्रेश करें'), onTap: () => loadOrder(showLoader: false)));
        continue;
      }
      cards.add(BookingCode(
        key: ValueKey('otp-$id-$start'), start: start, subject: label,
        data: Map<String, dynamic>.from(data),
        reload: () => loadOrder(showLoader: false),
        issueStart: !start ? null : () async {
          await BookingApi.request('/api/v1/bookings/$id/service-start-otp/',
              method: 'POST', data: const {});
        },
      ));
    }
    return cards;
  }

  bool _hasRecovery(Map<String, dynamic> row) => disputes.any((item) =>
      item['booking_id'].toString() == row['booking_id'].toString() &&
      item['rework_proposal']?['status'] == 'pending_customer');

  bool _extraDue(Map<String, dynamic> proposal) =>
      proposal['status'] == 'approved' && proposal['payment_choice'] == 'separate' &&
      proposal['payment_status'] == 'pending' && paise(proposal['total_amount']) > 0 &&
      !paymentOnHold(order?['payments'], 'extra_work', extraId: int.tryParse('${proposal['id']}'));

  bool _needsDecision(Map<String, dynamic> row) =>
      row['booking_status'] != 'cancelled' &&
      (_hasRecovery(row) || (row['quote']?['status'] == 'pending_customer' && row['booking_status'] == 'in_progress') ||
        moneyRows(row['extra_work']).any((p) => p['status'] == 'pending_customer' || _extraDue(p)));

  Widget _serviceLink(Map<String, dynamic> row) {
    final t = AirwayText.tr;
    final status = row['booking_status']?.toString() ?? 'pending';
    final worker = row['worker']?['name']?.toString();
    final when = moneyDate(row['scheduled_at']);
    final review = _needsDecision(row);
    final complete = status == 'completed';
    final tone = review ? BillTone.now : complete ? BillTone.paid :
        status == 'cancelled' ? sub : BillTone.later;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 13, vertical: 3),
      minLeadingWidth: 0, horizontalTitleGap: 11,
      leading: Icon(complete ? Icons.task_alt_rounded : review
          ? Icons.pending_actions_rounded : Icons.event_outlined, size: 21, color: tone),
      title: Text(_serviceName(row), style: CustomerUi.title),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (when.isNotEmpty) Text(when, style: CustomerUi.detail),
        if (worker != null || review || status == 'cancelled' || complete)
          Text(review ? t('Review request', 'अनुरोध देखें') :
              [if (worker != null) worker, if (complete || status == 'cancelled' || row['visit_overdue'] == true) _rowStatus(row, status)].join(' · '),
              style: CustomerUi.action.copyWith(color: tone)),
      ]),
      trailing: const Icon(Icons.chevron_right_rounded, color: sub, size: 20),
      onTap: () => _go(1, target: _rowKey(row)),
    );
  }

  Widget _visitList(List<Map<String, dynamic>> visits) {
    final t = AirwayText.tr;
    final only = visits.length == 1 ? visits.single : null;
    final track = only != null && !_awaitingAdvance && order?['checkout_expired'] != true &&
        ['confirmed', 'assigned', 'in_progress'].contains(only['booking_status']);
    return CustomerPanel(padding: EdgeInsets.zero,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final row in visits) ...[
          if (row != visits.first) const Divider(height: 1, indent: 15, endIndent: 15, color: line),
          _serviceLink(row),
        ],
        if (track) ...[
          const Divider(height: 1, indent: 15, endIndent: 15, color: line),
          TextButton.icon(onPressed: _busy ? null : () => trackService(only),
              icon: const Icon(Icons.near_me_outlined, size: 17),
              label: Text(t('Track visit', 'विज़िट ट्रैक करें'))),
        ],
      ]));
  }

  Widget _visitDetails(List<Map<String, dynamic>> rows) {
    final t = AirwayText.tr;
    final selected = rows.where((r) => _rowKey(r) == _selectedVisit).firstOrNull ??
        rows.where(_needsDecision).firstOrNull ??
        rows.where((r) => r['booking_status'] == 'in_progress').firstOrNull ??
        rows.where((r) => !['cancelled','completed'].contains(r['booking_status'])).firstOrNull ??
        rows.firstOrNull;
    if (selected == null) return const SizedBox.shrink();
    final group = moneyRows(order?['appointment_groups']).where((g) =>
        g['id'] == selected['appointment_group_id']).firstOrNull;
    final members = rows.where((r) => r['appointment_group_id'] == group?['id'] &&
        r['booking_status'] != 'cancelled').toList();
    final groupId = int.tryParse(group?['id'].toString() ?? '');
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (rows.length > 1) ...[
        CustomerPanel(padding: EdgeInsets.zero, child: ExpansionTile(
          key: ValueKey(selected['booking_id']),
          tilePadding: const EdgeInsets.symmetric(horizontal: 14),
          shape: const Border(), collapsedShape: const Border(),
          title: Text(t('Switch service · ${rows.length}', 'सेवा बदलें · ${rows.length}'),
              style: CustomerUi.title),
          children: [for (final row in rows) if (row != selected) _serviceLink(row)],
        )),
        const SizedBox(height: 10),
      ],
      KeyedSubtree(key: _rowKey(selected), child: serviceRow(selected)),
      if (selected['booking_status'] != 'cancelled' && groupId != null && members.length > 1 && members.every((row) => row['can_cancel'] == true)
          && ['pending', 'confirmed', 'assigned'].contains(group?['status']))
        TextButton(onPressed: _busy ? null : () => _edit(() => cancelAppointmentGroup(groupId, members)),
          style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
          child: Text(t('Cancel entire appointment', 'पूरा अपॉइंटमेंट रद्द करें'))),
    ]);
  }

  Widget _visitBalances(List<Map<String, dynamic>> groups, List<Map<String, dynamic>> rows) {
    final t = AirwayText.tr;
    return Padding(padding: const EdgeInsets.only(top: 12),
      child: CustomerPanel(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(t('Balance by visit', 'हर विज़िट की शेष राशि'), style: CustomerUi.title),
        for (final group in groups)
          Builder(builder: (context) {
            final names = rows.where((r) => r['appointment_group_id'] == group['id'] &&
                r['booking_status'] != 'cancelled').map(_serviceName).join(', ');
            final ready = _canPayGroup(group);
            final expired = group['status'] == 'cancelled' && rows.any((r) =>
                r['appointment_group_id'] == group['id'] && r['service_expired'] == true);
            final status = expired ? t('Expired', 'समय समाप्त')
                : group['status'] == 'cancelled' ? t('Cancelled', 'रद्द')
                : group['balance_paid'] == true ? t('Paid', 'भुगतान हो गया')
                : group['payment_check_pending'] == true ? t('Checking', 'जाँच जारी')
                : group['cash_review_pending'] == true ? t('Review cash', 'नकद जाँचें')
                : ready ? t('Due now', 'अभी देय') : t('Due later', 'बाद में देय');
            return BillLine('#${group['group_number']} · $status',
                group['balance_paid'] == true || group['status'] == 'cancelled' ? '—' : rupees(group['balance_due']),
                tone: ready ? BillTone.now : group['balance_paid'] == true ? BillTone.paid : sub,
                note: [if (names.isNotEmpty) names, moneyDate(group['scheduled_at'])].join(' · '));
          }),
      ])));
  }

  Future<void> _chooseBalance(List<Map<String, dynamic>> groups, List<Map<String, dynamic>> rows) async {
    final t = AirwayText.tr;
    final id = groups.length == 1 ? int.tryParse(groups.single['id'].toString()) :
        await showModalBottomSheet<int>(
          context: context, showDragHandle: true, useSafeArea: true, isScrollControlled: true,
          builder: (sheet) => SafeArea(top: false, child: ListView(shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 14), children: [
              Text(t('Which visit are you paying for?', 'किस विज़िट का भुगतान करेंगे?'), style: CustomerUi.heading),
              for (final g in groups) ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('#${g['group_number']} · ${rows.where((r) => r['appointment_group_id'] == g['id'] &&
                    r['booking_status'] != 'cancelled').map(_serviceName).join(', ')}', style: CustomerUi.title),
                subtitle: Text([moneyDate(g['scheduled_at']), g['cash_available'] == true
                    ? t('Online, wallet or cash', 'ऑनलाइन, वॉलेट या नकद')
                    : t('Online or wallet', 'ऑनलाइन या वॉलेट')].join('\n'), style: CustomerUi.detail),
                trailing: Text(rupees(g['balance_due']), style: CustomerUi.action),
                onTap: () => Navigator.pop(sheet, int.tryParse(g['id'].toString()))),
            ])),
        );
    if (mounted && id != null) await startPayment(appointmentGroupId: id);
  }

  Widget orderBody() {
    final rows = (order?['items'] as List? ?? []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    final advanceReady = order?['ready_for_advance'] == true;
    final balanceReady = order?['ready_for_balance'] == true;
    final legacyReady = order?['ready_for_legacy_payment'] == true;
    final hasAppointmentGroups =
        (order?['appointment_groups'] as List? ?? []).isNotEmpty;
    final footerPaymentReady =
        advanceReady || (balanceReady && !hasAppointmentGroups) || legacyReady;
    final money = moneySummary(order!);
    final cancelled = money['cancelled'] == true || order?['status'] == 'cancelled';
    final retained = rows.where((row) => row['booking_status'] == 'cancelled' &&
        row['cancellation_policy']?['same_service_day'] == true)
        .fold<int>(0, (sum, row) => sum + paise(row['cancellation_policy']?['retained_advance']));
    final expiredVisit = rows.isNotEmpty && rows.every((row) => row['service_expired'] == true);
    final noticeKeys = <String>{};
    final paid = money['fully_paid'] == true || (money.isEmpty && order?['legacy_paid'] == true);
    final t = AirwayText.tr;
    final groups = moneyRows(order?['appointment_groups']);
    final checkoutExpiry = DateTime.tryParse(order?['checkout_expires_at']?.toString() ?? '')?.toLocal();
    final checkoutExpiryKind = order?['checkout_expiry_kind']?.toString();
    final expired = money['checkout_expired'] == true || order?['checkout_expired'] == true || (advanceReady && _holdEnded);
    final checks = moneyRows(order?['payments']).where((p) => p['can_check'] == true || needsPaymentCheck(p)).toList();
    final receipts = moneyRows(order?['cash_reviews']);
    final checking = checks.any(needsPaymentCheck) || (expired && checkoutExpiryKind == 'payment_attempt');
    final due = paise(order?[advanceReady ? 'advance_due' : balanceReady ? 'balance_due' : 'legacy_payment_due']);
    final showPayment = footerPaymentReady && !expired && due > 0 &&
        !paymentOnHold(order?['payments'], advanceReady ? 'advance' : balanceReady ? 'balance' : 'legacy') &&
        !paid && !cancelled;
    final payable = groups.where(_canPayGroup).toList();
    final groupReview = !showPayment && !cancelled && !expired && !paid && payable.isNotEmpty;
    final codes = _section != 0 || cancelled || expired ? <Widget>[] : _codes(rows);
    final inline = MediaQuery.sizeOf(context).height < 480 ||
        MediaQuery.viewInsetsOf(context).bottom > 0 || MediaQuery.textScalerOf(context).scale(14) > 21;
    final decisions = rows.where(_needsDecision).toList();
    final needsBill = _section == 0 && (checking || receipts.isNotEmpty);
    final paymentAction = _section != 1 && (showPayment || groupReview);
    final label = needsBill ? receipts.isNotEmpty ? t('Review cash payment', 'नकद भुगतान देखें')
          : t('Check payment status', 'भुगतान की स्थिति देखें')
        : showPayment ? advanceReady
          ? t('Review & pay advance · ₹${decimalAmount(due)}', 'अग्रिम देखें और दें · ₹${decimalAmount(due)}')
          : t('Review payment · ₹${decimalAmount(due)}', 'भुगतान देखें · ₹${decimalAmount(due)}')
        : payable.length == 1
          ? t('Review balance · ${rupees(payable.single['balance_due'])}', 'शेष राशि देखें · ${rupees(payable.single['balance_due'])}')
          : t('Choose a visit to pay', 'भुगतान के लिए विज़िट चुनें');
    final actions = !needsBill && !paymentAction ? const SizedBox.shrink() : Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      decoration: const BoxDecoration(color: Colors.white, border: Border(top: BorderSide(color: line))),
      width: double.infinity,
      child: FilledButton(style: CustomerUi.primary,
        onPressed: _busy ? null : () {
          if (needsBill) {
            _go(2);
          } else if (showPayment) {
            startPayment();
          } else {
            _chooseBalance(payable, rows);
          }
        },
        child: paying ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(
            strokeWidth: 2, color: Colors.white)) : Text(label, textAlign: TextAlign.center)),
    );
    final visibleOrder = expired ? <String, dynamic>{...order!, 'checkout_expired': true} : order!;
    final visits = [...rows]..sort((a, b) {
      int priority(Map row) => switch (row['booking_status']) {
        'in_progress' => 0, 'completed' || 'cancelled' => 2, _ => 1,
      };
      final comparison = priority(a).compareTo(priority(b));
      return comparison != 0 ? comparison : a['scheduled_at'].toString().compareTo(b['scheduled_at'].toString());
    });
    final closed = visits.isNotEmpty && visits.every((r) =>
        ['cancelled', 'completed', 'disputed'].contains(r['booking_status']));
    return Column(children: [
      if (!inline) Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 9), child: _shortcuts()),
      Expanded(child: RefreshIndicator(
        color: accent, onRefresh: () => loadOrder(showLoader: false),
        notificationPredicate: (n) => n.depth == 0 && !_busy,
        child: SingleChildScrollView(
          key: ValueKey(_section),
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (inline) ...[_shortcuts(), const SizedBox(height: 10)],
            if (_section == 0) ...[
              if (cancelled || expired)
                BookingHeadline(
                  inactive: true, icon: cancelled ? Icons.event_busy_outlined : Icons.timer_outlined,
                  eyebrow: visits.isEmpty ? t('Booking', 'बुकिंग') : _serviceName(visits.first),
                  title: checking ? t('Checking payment', 'भुगतान की जाँच जारी है') : cancelled
                      ? (expiredVisit ? t('Appointment expired', 'विज़िट का समय निकल गया')
                          : t('Order cancelled', 'ऑर्डर रद्द हुआ')) : t('Checkout expired', 'समय समाप्त हुआ'),
                  detail: checking
                      ? t('Wait for confirmation before retrying.', 'दोबारा भुगतान से पहले पुष्टि का इंतज़ार करें।')
                      : expiredVisit ? t('No professional confirmed in time. No cancellation fee. See Bill for refund updates.',
                          'तय समय तक पुष्टि नहीं हुई। रद्द करने का शुल्क नहीं लगेगा। रिफ़ंड की जानकारी बिल में देखें।')
                      : cancelled && retained > 0
                        ? t('AIRway kept ₹${decimalAmount(retained)} from your advance for same-day cancellations. That amount is non-refundable. No further payment is due.',
                            'सेवा की तारीख पर रद्द करने के कारण ₹${decimalAmount(retained)} अग्रिम AIRway के पास रहा। यह राशि वापस नहीं मिलेगी। कोई और भुगतान नहीं करना है।')
                      : cancelled ? t('See your bill for any refunds.', 'रिफ़ंड की जानकारी बिल में देखें।')
                      : t('Your slot is no longer held. Choose another time to book.', 'पुराना स्लॉट उपलब्ध नहीं है। नया समय चुनें।'),
                )
              else
                orderProgress(rows, paid,
                    double.tryParse(order?['advance_percentage'].toString() ?? '') ?? 30,
                    rows.any((r) => r['quote']?['status'] == 'accepted')),
              ...codes,
              if (!cancelled && !expired)
                for (final row in visits.where((r) =>
                    (['slot_passed','no_match','help_requested','visit_review'].contains(r['follow_up']) ||
                      r['visit_overdue'] == true) &&
                    noticeKeys.add(r['appointment_group_id'] == null
                        ? 'line-${r['booking_id']}' : 'group-${r['appointment_group_id']}')))
                  _followUpNotice(row, overview: true),
            ],
            if (_section != 1 && advanceReady && !expired && !cancelled && checkoutExpiry != null)
              Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text(
                  t('Slot held until ${moneyDate(checkoutExpiry)}', 'स्लॉट ${moneyDate(checkoutExpiry)} तक सुरक्षित है'),
                  style: CustomerUi.action.copyWith(color: BillTone.now), textAlign: TextAlign.center)),
            if (_section == 2) ...[
              if ((cancelled || expired) && !checking)
                Padding(padding: const EdgeInsets.only(bottom: 12), child: Text(
                    cancelled ? (expiredVisit ? t('Appointment expired', 'विज़िट का समय निकल गया')
                          : t('Order cancelled', 'ऑर्डर रद्द हुआ')) : t('Checkout expired', 'समय समाप्त हुआ'),
                    style: CustomerUi.title)),
              for (final receipt in receipts)
                CashReviewCard(receipt: receipt, busy: _busy, onDecision: (confirmed) => reviewCash(receipt, confirmed)),
              for (final p in checks) _paymentNotice(p),
              if (expired && checking && checks.isEmpty)
                _notice(Icons.hourglass_top_rounded, t('Verifying payment', 'भुगतान की जाँच जारी है'),
                    t('Wait for confirmation before trying again.', 'दोबारा भुगतान से पहले पुष्टि का इंतज़ार करें।'),
                    action: t('Refresh', 'रीफ़्रेश करें'), onTap: () => loadOrder(showLoader: false)),
            ],
            if (_section != 1 && !cancelled && !expired)
              for (final row in decisions)
                _notice(Icons.fact_check_outlined, _serviceName(row),
                    _hasRecovery(row) ? t('A follow-up visit is proposed.', 'दोबारा सेवा का प्रस्ताव है।')
                    : row['quote']?['status'] == 'pending_customer'
                      ? t('Your estimate is ready.', 'काम का अनुमान तैयार है।')
                      : moneyRows(row['extra_work']).any(_extraDue)
                      ? t('Pay for approved extra work online in Visit details.', 'मंज़ूर अतिरिक्त काम का भुगतान विज़िट में ऑनलाइन करें।')
                      : t('Check the additional work and its cost.', 'अतिरिक्त काम और उसका खर्च देखें।'),
                    action: t('Review request', 'अनुरोध देखें'), onTap: () => _go(1, target: _rowKey(row))),
            if (_section == 0) ...[
              const SizedBox(height: 12),
              BookingAmounts(visibleOrder, onBill: () => _go(2)),
              if (moneyRows(visibleOrder['refunds']).isNotEmpty)
                OutlinedButton.icon(onPressed: () => _go(2),
                  icon: const Icon(Icons.undo_rounded, size: 18),
                  label: Text(t('Track refund', 'रिफ़ंड देखें'))),
              if (visits.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(closed ? t('Service record', 'सेवा रिकॉर्ड') : visits.length == 1
                    ? t('Your visit', 'आपकी विज़िट') : t('Your services', 'आपकी सेवाएँ'), style: CustomerUi.title),
                const SizedBox(height: 8),
                if (visits.length <= 2) _visitList(visits) else ...[
                  _visitList([visits.first]),
                  ExpansionTile(
                    shape: const Border(), collapsedShape: const Border(),
                    title: Text(t('Other services (${visits.length - 1})', 'बाकी सेवाएँ (${visits.length - 1})'),
                        style: CustomerUi.action), children: [_visitList(visits.skip(1).toList())]),
                ],
              ],
              if (order?['recurring_wash_plan'] is Map) ...[
                const SizedBox(height: 12),
                recurringWashSection(Map<String, dynamic>.from(order!['recurring_wash_plan'] as Map)),
              ],
            ] else if (_section == 1)
              _visitDetails(visits)
            else
              OrderMoneyPanel(visibleOrder,
                onConfirm: _busy ? null : _confirmReceipt, onSupport: _busy ? null : _refundHelp,
                visits: groups.length > 1 && !expired && !cancelled ? _visitBalances(groups, rows) : null,
                onStatement: () => showOrderStatement(context, visibleOrder)),
            const SizedBox(height: 8),
            Wrap(alignment: WrapAlignment.center, spacing: 12, children: [
              TextButton.icon(icon: const Icon(Icons.support_agent_rounded, size: 18),
                onPressed: _busy ? null : () => showBookingEnquiry(context, widget.orderId),
                label: Text(t('Ask about this booking', 'इस बुकिंग के बारे में पूछें'))),
              if (!widget.fromBookings)
                TextButton(onPressed: _busy ? null : _bookings,
                  child: Text(t('My bookings', 'मेरी बुकिंग'))),
            ]),
            if (inline) actions,
          ]),
        ),
      )),
      if (!inline) actions,
    ]);
  }

  Widget orderProgress(List<Map<String, dynamic>> rows, bool paid, double advancePercentage, bool acceptedInspectionQuote) {
    final percent = advancePercentage.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
    final t = AirwayText.tr;
    final visits = rows.where((row) => row['booking_status'] != 'cancelled').toList();
    bool done(Map<String, dynamic> row) => row['booking_status'] == 'completed' || row['completion_verified'] == true;
    final finished = visits.where(done).length;
    final complete = visits.isNotEmpty && finished == visits.length;
    final assigned = visits.isNotEmpty && visits.every((row) => done(row) ||
        ['assigned', 'in_progress'].contains(row['booking_status']));
    final checking = moneyRows(order?['payments']).any(needsPaymentCheck);
    final cash = moneyRows(order?['cash_reviews']).isNotEmpty;
    final active = visits.any((r) => r['booking_status'] == 'in_progress');
    final arrived = visits.any((r) => ['assigned', 'confirmed'].contains(r['booking_status']) && r['service_start_otp'] is Map);
    final finishCode = visits.any((r) => r['booking_status'] == 'in_progress' && r['completion_otp'] is Map);
    final delayed = visits.any((r) => const ['no_match', 'help_requested'].contains(r['follow_up']));
    final reviewing = visits.any((r) => r['visit_overdue'] == true ||
        const ['visit_review', 'slot_passed'].contains(r['follow_up']));
    final groups = moneyRows(order?['appointment_groups']);
    final balance = groups.any(_canPayGroup) || (groups.isEmpty && order?['ready_for_balance'] == true);
    final (title, detail, icon) = switch (true) {
      _ when cash => (t('Review cash payment', 'नकद भुगतान देखें'),
          t('Confirm only the cash you handed over.', 'केवल दिए गए नकद की पुष्टि करें।'), Icons.payments_outlined),
      _ when checking => (t('Checking your payment', 'भुगतान की जाँच जारी है'),
          t('Wait for confirmation before paying again.', 'दोबारा भुगतान से पहले पुष्टि का इंतज़ार करें।'), Icons.hourglass_top_rounded),
      _ when visits.any(_needsDecision) => (t('Review a request', 'अनुरोध देखें'),
          t('Check the price and details before you decide.', 'फ़ैसला लेने से पहले राशि और विवरण जाँचें।'), Icons.fact_check_outlined),
      _ when order?['ready_for_advance'] == true => (t('Advance payment pending', 'अग्रिम भुगतान बाकी है'),
          acceptedInspectionQuote ? t('Review the initial payment for your estimate.', 'अनुमान का पहला भुगतान देखें।')
            : t('Pay the $percent% advance online. Professional matching starts after payment is verified.', 'ऑनलाइन $percent% अग्रिम दें। भुगतान की पुष्टि के बाद प्रोफ़ेशनल की तलाश शुरू होगी।'),
          Icons.event_available_rounded),
      _ when order?['ready_for_legacy_payment'] == true => (t('Confirm your booking', 'बुकिंग पक्की करें'),
          t('Review the total before you pay.', 'भुगतान से पहले कुल राशि देखें।'), Icons.receipt_long_outlined),
      _ when finishCode => (t('Check the work', 'काम जाँचें'),
          t('Share the completion OTP only after checking this service.', 'इस सेवा को जाँचने के बाद ही पूरा होने का OTP बताएँ।'), Icons.task_alt_rounded),
      _ when arrived => (t('Professional arrived', 'प्रोफ़ेशनल पहुँच गए हैं'),
          t('Check their name before sharing the start OTP.', 'शुरू करने का OTP बताने से पहले नाम जाँचें।'), Icons.badge_outlined),
      _ when balance && acceptedInspectionQuote && !complete => (
          t('Estimate approved', 'अनुमान मंज़ूर हुआ'),
          t('Review the remaining amount for the approved work.', 'मंज़ूर काम की बाकी राशि जाँचें।'),
          Icons.receipt_long_outlined),
      _ when balance => (complete ? t('Work complete', 'काम पूरा हुआ') : t('Visit balance ready', 'विज़िट का भुगतान बाकी है'),
          groups.length > 1 ? t('Pay for the verified visit. Other visits stay separate.', 'पूरी हुई विज़िट का भुगतान करें। बाकी विज़िट अलग रहेंगी।')
            : t('Review the final amount and choose how to pay.', 'अंतिम राशि जाँचें और भुगतान का तरीका चुनें।'), Icons.receipt_long_outlined),
      _ when complete && paid => (t('Service complete', 'सेवा पूरी हुई'),
          t('Payment received. Your statement is saved in Bill.', 'भुगतान मिल गया। विवरण बिल में है।'), Icons.check_circle_outline),
      _ when complete => (t('Work complete', 'काम पूरा हुआ'),
          t('See Bill for the latest balance and receipts.', 'बाकी राशि और रसीदें बिल में देखें।'), Icons.task_alt_rounded),
      _ when active && visits.any((r) => r['booking_mode'] == 'inspection' &&
          r['booking_status'] == 'in_progress' && r['quote'] == null) =>
          (t('Inspection in progress', 'जाँच जारी है'),
           t('Review the estimate here before approving repairs.', 'मरम्मत मंज़ूर करने से पहले यहीं अनुमान देखें।'), Icons.search_rounded),
      _ when active => (t('Work in progress', 'काम जारी है'),
          t('Your completion OTP will appear when requested. Check the work first.', 'अनुरोध पर यहाँ OTP दिखेगा। पहले काम जाँचें।'), Icons.handyman_outlined),
      _ when reviewing => (t('Visit under review', 'विज़िट की समीक्षा जारी है'),
          t('Check Visit details for updates.', 'अपडेट के लिए विज़िट खोलें।'), Icons.support_agent_rounded),
      _ when delayed => (t('Limited availability', 'इस समय कम प्रोफ़ेशनल उपलब्ध हैं'),
          t('Keep this time or choose another slot.', 'यही समय रखें या दूसरा समय चुनें।'), Icons.schedule_rounded),
      _ when assigned => (t('Professional assigned', 'प्रोफ़ेशनल मिला'),
          t('Your start OTP will appear here when they arrive.', 'प्रोफ़ेशनल के आने पर शुरू करने का OTP यहीं दिखेगा।'), Icons.person_pin_circle_outlined),
      _ when visits.any((row) => row['booking_status'] == 'disputed') =>
          (t('Under review', 'समीक्षा जारी है'), t('Check Visit details for updates.', 'अपडेट के लिए विज़िट खोलें।'), Icons.support_agent_rounded),
      _ => (t('Finding a professional', 'प्रोफ़ेशनल की तलाश जारी है'),
          t('We’ll show the name here once your visit is accepted.', 'अपॉइंटमेंट स्वीकार होने पर यहाँ नाम दिखेगा।'), Icons.person_search_outlined),
    };
    final needsAction = cash || checking || delayed || balance || visits.any(_needsDecision) ||
        order?['ready_for_advance'] == true || order?['ready_for_legacy_payment'] == true;
    return BookingHeadline(
      icon: icon, eyebrow: visits.length > 1
          ? t('$finished of ${visits.length} services completed', '$finished / ${visits.length} सेवाएँ पूरी')
          : visits.isNotEmpty ? _serviceName(visits.first) : t('Booking', 'बुकिंग'),
      tone: needsAction ? const Color(0xFF805226) : complete || arrived || finishCode
          ? BillTone.paid : BillTone.later,
      title: title, detail: detail,
    );
  }

  Widget serviceRow(Map<String, dynamic> row) {
    final snapshot = Map<String, dynamic>.from(row['service'] ?? {});
    final status = row['booking_status']?.toString() ?? 'pending';
    final worker = row['worker'] is Map ? Map<String, dynamic>.from(row['worker']) : null;
    final scheduled = row['scheduled_at'] == null ? '' : DateFormatForOrder.format(row['scheduled_at'].toString());
    final t = AirwayText.tr;
    final refunds = _bookingLevelRefunds(row);
    final retained = row['cancellation_policy']?['retained_advance'];
    final entries = moneyRows(row['form_responses']);
    final photos = moneyRows(row['work_evidence']);
    final complete = status == 'completed';
    final noShow = status == 'assigned' && row['can_report_no_show'] == true;
    final variant = [
      if (snapshot['variant_title'] != null) snapshot['variant_title'],
      if (snapshot['unit_label']?.toString().isNotEmpty == true)
        '${row['quantity']} ${snapshot['unit_label']}',
    ].join(' · ');
    return Padding(padding: const EdgeInsets.only(bottom: 12), child: CustomerPanel(
      padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(spacing: 8, runSpacing: 6, alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text([if (row['appointment_group_number'] != null)
                t('Appointment ${row['appointment_group_number']}', 'अपॉइंटमेंट ${row['appointment_group_number']}'),
                '#${row['booking_id']}'].join(' · '), style: CustomerUi.detail),
            BookingTag(_rowStatus(row, status), tone: status == 'cancelled' ? sub :
                complete ? BillTone.paid : BillTone.later),
          ]),
        const SizedBox(height: 9),
        Wrap(alignment: WrapAlignment.spaceBetween, spacing: 8, runSpacing: 5, children: [
          Text(_serviceName(row), style: CustomerUi.heading),
          Text(rupees(row['line_total']), style: CustomerUi.title),
        ]),
        if (status == 'cancelled' && paise(retained) > 0 && row['cancellation_policy']?['same_service_day'] == true)
          Padding(padding: const EdgeInsets.only(top: 8), child: Text(
            t('Cancelled on the service date. AIRway kept the ${rupees(retained)} advance. No advance refund or further payment.',
              'सेवा की तारीख पर रद्द किया। ${rupees(retained)} अग्रिम AIRway के पास रहा। अग्रिम वापस नहीं मिलेगा और बाकी भुगतान नहीं देना है।'),
            style: CustomerUi.detail.copyWith(color: CustomerUi.amber, fontWeight: FontWeight.w700))),
        if (variant.isNotEmpty) Text(variant, style: CustomerUi.detail),
        const Divider(height: 22, color: line),
        if (scheduled.isNotEmpty) Text(scheduled, style: CustomerUi.title),
        if (row['drop_scheduled_at']?.toString().isNotEmpty == true)
          Text('${t('Expected drop-off', 'अपेक्षित ड्रॉप-ऑफ़')} · ${moneyDate(row['drop_scheduled_at'])}', style: CustomerUi.detail),
        if (row['appointment_group_message']?.toString().trim().isNotEmpty == true)
          Text('${t('Your note', 'आपका संदेश')} · ${row['appointment_group_message']}', style: CustomerUi.detail),
        if (worker != null) ...[
          const SizedBox(height: 7),
          Row(children: [
            const Icon(Icons.person_outline_rounded, size: 18, color: accent),
            const SizedBox(width: 6),
            Expanded(child: Text(worker['name']?.toString() ?? t('Professional assigned', 'प्रोफ़ेशनल मिला'),
                style: CustomerUi.title)),
          ]),
        ],
        if (row['follow_up'] != null && row['follow_up'] != 'matching') _followUpNotice(row),
        if (row['quote'] is Map) ...[const SizedBox(height: 10), _quoteCard(row)],
        extraWorkSection(row),
        if (row['completion_otp'] is Map || row['service_start_otp'] is Map)
          OutlinedButton.icon(onPressed: () => _go(0),
              icon: const Icon(Icons.lock_outline_rounded, size: 17),
              label: Text(t('View OTP in Overview', 'सारांश में OTP देखें'))),
        if (complete && row['completion_verified'] == true && snapshot['service_id'] != null) ...[
          const SizedBox(height: 9),
          OutlinedButton.icon(onPressed: _busy ? null : () => _bookServiceAgain(row),
              icon: const Icon(Icons.replay_rounded, size: 18),
              label: Text(t('Book again', 'फिर से बुक करें'))),
          TextButton.icon(onPressed: _busy ? null : () => _repeatReminder(row),
              icon: const Icon(Icons.notifications_outlined, size: 18),
              label: Text(row['repeat_reminder'] is Map && row['repeat_reminder']['state'] == 'waiting'
                  ? t('Manage reminder', 'रिमाइंडर प्रबंधित करें') : t('Remind me later', 'बाद में याद दिलाएँ'))),
          if (worker != null)
            TextButton.icon(onPressed: _busy ? null : () => _bookServiceAgain(row, sameProfessional: true),
                icon: const Icon(Icons.person_outline_rounded, size: 18),
                label: Text(t('Request same professional', 'वही प्रोफ़ेशनल अनुरोध करें'))),
          if (worker != null)
            Text(t('We will try the same professional first if available. Current prices and time slots apply.',
                'उपलब्ध होने पर पहले उसी प्रोफ़ेशनल को अनुरोध भेजेंगे। मौजूदा कीमत और समय लागू होंगे।'),
                style: CustomerUi.detail),
        ],
        if (complete && worker != null) ...[
          const SizedBox(height: 9),
          if (row['customer_has_rated'] == true)
            Text(t('Thanks for your rating', 'रेटिंग के लिए धन्यवाद'), style: CustomerUi.action)
          else
            FilledButton.icon(style: CustomerUi.primary, icon: const Icon(Icons.star_outline_rounded, size: 19),
              onPressed: _busy ? null : () => _edit(() => rateProfessional(row)),
              label: Text(t('Rate professional', 'रेटिंग दें'))),
        ],
        if (status != 'cancelled' && order?['checkout_expired'] != true) ...[
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 4, children: [
            if (!_awaitingAdvance && row['visit_overdue'] != true)
              OutlinedButton.icon(onPressed: _busy ? null : () => trackService(row),
                icon: const Icon(Icons.route_outlined, size: 17),
                label: Text(complete ? t('Service timeline', 'सेवा के चरण') : t('Track service', 'सेवा ट्रैक करें'))),
            if (row['can_reschedule'] == true)
              OutlinedButton.icon(onPressed: _busy || _rescheduling ? null : () => _edit(() => rescheduleService(row)),
                icon: const Icon(Icons.edit_calendar_outlined, size: 17),
                label: Text(t('Reschedule', 'समय बदलें'))),
          ]),
        ],
        if (entries.isNotEmpty || photos.isNotEmpty)
          ExpansionTile(
            tilePadding: EdgeInsets.zero, shape: const Border(), collapsedShape: const Border(),
            title: Text(t('Service details & photos', 'सेवा की जानकारी और फ़ोटो'), style: CustomerUi.title),
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final answer in entries) ...[
                Text('${answer['label'] ?? answer['key']} · ${answer['value'] ?? ''}', style: CustomerUi.detail),
                if (answer['photo_url']?.toString().isNotEmpty == true) BookingPhoto(answer['photo_url'].toString()),
                const SizedBox(height: 8),
              ],
              for (final photo in photos) ...[
                Text(photo['stage'] == 'before' ? t('Before work', 'काम से पहले') : t('After work', 'काम के बाद'),
                    style: CustomerUi.title),
                if (photo['created_at'] != null) Text(moneyDate(photo['created_at']), style: CustomerUi.detail),
                if (photo['note']?.toString().isNotEmpty == true) Text(photo['note'].toString(), style: CustomerUi.detail),
                if (photo['photo_url']?.toString().isNotEmpty == true) BookingPhoto(photo['photo_url'].toString()),
                const SizedBox(height: 10),
              ],
            ],
          ),
        if (refunds.isNotEmpty) refundSection(refunds),
        if (row['quality_policy'] is Map && (row['quality_policy']['warranty_terms']?.toString().trim().isNotEmpty ?? false))
          Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text(
            "${t('Warranty terms', 'वारंटी की शर्तें')}: ${row['quality_policy']['warranty_terms']}",
            style: CustomerUi.detail)),
        disputeSection(row),
        if (status == 'in_progress' || complete || row['can_cancel'] == true || row['can_report_no_show'] == true)
          const Divider(height: 18, color: line),
        Wrap(spacing: 6, children: [
          if (status == 'assigned' || (status == 'confirmed' && worker != null))
            TextButton.icon(onPressed: _busy ? null : () => _requestReplacement(row),
              icon: const Icon(Icons.support_agent_rounded, size: 18),
              label: Text(t('Request replacement', 'प्रोफ़ेशनल बदलने का अनुरोध'))),
          if (status == 'in_progress' || complete || row['can_report_no_show'] == true)
            TextButton.icon(icon: const Icon(Icons.support_agent_rounded, size: 18),
              onPressed: _busy ? null : () => _edit(() => raiseDispute(row, isNoShow: noShow)),
              label: Text(noShow ? t('Report no-show', 'न आने की रिपोर्ट करें') : t('Report a problem', 'समस्या बताएँ'))),
          if (row['can_cancel'] == true)
            TextButton(onPressed: _busy ? null : () => _edit(() => cancelService(row)),
              style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
              child: Text(t('Cancel service', 'सेवा रद्द करें'))),
        ]),
      ]),
    ));
  }

  Widget _quoteCard(Map<String, dynamic> row) {
    final quote = Map<String, dynamic>.from(row['quote'] as Map);
    final quoteStatus = quote['status']?.toString() ?? '';
    final lineItems = (quote['line_items'] as List? ?? [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: pale,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Expanded(child: Text(AirwayText.tr('Inspection estimate', 'निरीक्षण का अनुमान'), style: TextStyle(fontWeight: FontWeight.w900, color: ink))),
            Text('v${quote['version']}', style: const TextStyle(color: sub, fontSize: 11)),
          ]),
          const SizedBox(height: 7),
          for (final item in lineItems)
            Padding(
              padding: const EdgeInsets.only(bottom: 5),
              child: Row(children: [
                Expanded(child: Text('${item['description']} • ${item['type']}',
                    style: const TextStyle(color: sub, fontSize: 12))),
                Text('₹${amount(item['line_total']).toStringAsFixed(2)}',
                    style: const TextStyle(fontWeight: FontWeight.w700, color: ink, fontSize: 12)),
              ]),
            ),
          const Divider(height: 16),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Expanded(child: Text(AirwayText.tr('Repair estimate including tax', 'टैक्स सहित मरम्मत अनुमान'), style: const TextStyle(fontWeight: FontWeight.w800, color: ink))),
            Text('₹${amount(quote['total_amount']).toStringAsFixed(2)}',
                style: const TextStyle(fontWeight: FontWeight.w900, color: accent, fontSize: 16)),
          ]),
          if (amount(quote['inspection_fee_credit']) > 0) ...[
            const Divider(height: 16),
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Expanded(child: Text(AirwayText.tr('Inspection payment credited', 'निरीक्षण भुगतान का क्रेडिट'), style: const TextStyle(color: sub, fontSize: 12))),
              Text('− ₹${amount(quote['inspection_fee_credit']).toStringAsFixed(2)}', style: const TextStyle(color: Color(0xFF2E7D52), fontWeight: FontWeight.w800, fontSize: 12)),
            ]),
            const SizedBox(height: 5),
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Expanded(child: Text(AirwayText.tr('Remaining repair balance', 'मरम्मत का बाकी भुगतान'), style: const TextStyle(color: ink, fontWeight: FontWeight.w900, fontSize: 13))),
              Text('₹${decimalAmount((paise(quote['total_amount']) - paise(quote['inspection_fee_credit'])).clamp(0, paise(quote['total_amount'])).toInt())}', style: const TextStyle(color: accent, fontWeight: FontWeight.w900, fontSize: 15)),
            ]),
          ],
          if (quote['notes']?.toString().isNotEmpty == true) ...[
            const SizedBox(height: 6),
            Text(quote['notes'].toString(), style: const TextStyle(color: sub, fontSize: 12)),
          ],
          const SizedBox(height: 7),
          Text(
            quoteStatus == 'pending_customer'
                ? AirwayText.tr('Please review this estimate and choose whether to approve it or request a revision.', 'इस अनुमान की समीक्षा करें और इसे स्वीकार करें या संशोधन माँगें।')
                : quoteStatus == 'accepted'
                    ? AirwayText.tr('You approved this estimate.', 'आपने यह अनुमान स्वीकार कर लिया है।')
                    : quoteStatus == 'rejected'
                        ? row['booking_status'] == 'cancelled'
                            ? AirwayText.tr('Repair declined.', 'मरम्मत अस्वीकार की गई।')
                            : AirwayText.tr('You requested a revised estimate.', 'आपने संशोधित अनुमान माँगा है।')
                        : AirwayText.tr('Estimate status: ${quoteStatus.replaceAll('_', ' ')}', 'अनुमान की स्थिति: ${quoteStatus.replaceAll('_', ' ')}'),
            style: const TextStyle(color: sub, fontSize: 12),
          ),
          if (quoteStatus == 'pending_customer' && row['booking_status'] == 'in_progress') ...[
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: OutlinedButton(
                onPressed: _quoteResponding ? null : () => respondToQuote(row, 'reject'),
                child: Text(AirwayText.tr('Request revision', 'संशोधन माँगें')),
              )),
              const SizedBox(width: 8),
              Expanded(child: FilledButton(
                onPressed: _quoteResponding ? null : () => respondToQuote(row, 'accept'),
                child: _quoteResponding
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(AirwayText.tr('Approve estimate', 'अनुमान स्वीकार करें')),
              )),
            ]),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: _quoteResponding ? null : () => respondToQuote(row, 'cancel'),
                style: TextButton.styleFrom(foregroundColor: Colors.red.shade700),
                child: Text(AirwayText.tr('Decline repair', 'मरम्मत नहीं करवानी')),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> respondToQuote(Map<String, dynamic> row, String decision) async {
    if (_quoteResponding) return;
    final bookingId = int.tryParse(row['booking_id']?.toString() ?? '');
    if (bookingId == null) return;
    if (decision == 'reject' || decision == 'cancel') {
      final isCancel = decision == 'cancel';
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(isCancel
              ? AirwayText.tr('Decline this repair?', 'क्या यह मरम्मत नहीं करवानी है?')
              : AirwayText.tr('Request a revised estimate?', 'संशोधित अनुमान माँगें?')),
          content: Text(isCancel
              ? AirwayText.tr('This repair booking will be closed. Your already-paid inspection visit fee will remain settled; no repair balance will be charged.', 'यह मरम्मत बुकिंग बंद हो जाएगी। पहले से दिया गया निरीक्षण शुल्क समायोजित रहेगा और मरम्मत का बाकी भुगतान नहीं लिया जाएगा।')
              : AirwayText.tr('The professional will be asked to review your feedback and submit a revised estimate.', 'प्रोफ़ेशनल से आपकी प्रतिक्रिया देखकर नया अनुमान भेजने को कहा जाएगा।')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: Text(AirwayText.tr('Go back', 'वापस जाएँ'))),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(isCancel
                  ? AirwayText.tr('Close repair booking', 'मरम्मत बुकिंग बंद करें')
                  : AirwayText.tr('Request revision', 'संशोधन माँगें')),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    setState(() => _quoteResponding = true);
    try {
      await BookingApi.request(
        '/api/v1/bookings/$bookingId/quote/respond/',
        method: 'POST',
        data: {
          'decision': decision, 'quote_id': row['quote']['id'],
          if (decision == 'accept' && row['quote']['inspection_fee_credit'] != null)
            'expected_credit': row['quote']['inspection_fee_credit'].toString(),
        },
      );
      await loadOrder(showLoader: false);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(decision == 'accept'
            ? 'Estimate approved. Your order total has been updated.'
            : decision == 'cancel' ? 'Repair closed. No repair balance due.'
            : 'Revision request sent to the professional.'),
      ));
    } catch (e) {
      if (mounted) {
        try {
          await loadOrder(showLoader: false);
        } catch (_) {}
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AirwayText.tr('Could not update estimate: $e', 'अनुमान अपडेट नहीं हो सका: $e'))),
        );
      }
    } finally {
      if (mounted) setState(() => _quoteResponding = false);
    }
  }

  Future<void> rateProfessional(Map<String, dynamic> row) async {
    final bookingId = int.tryParse(row['booking_id']?.toString() ?? '');
    if (bookingId == null) return;
    final result = await reviewProfessional(context, row);
    if (result == null || !mounted) return;
    try {
      await RatingApi.submitRating(
        bookingId: bookingId,
        rating: result.rating,
        ratingType: 'customer',
        comment: result.comment,
      );
      await loadOrder(showLoader: false);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Thank you. Your rating has been submitted.', 'धन्यवाद। आपकी रेटिंग भेज दी गई है।'))),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Could not submit rating: $e', 'रेटिंग भेजी नहीं जा सकी: $e'))),
      );
    }
  }

  List<Map<String, dynamic>> _bookingLevelRefunds(Map<String, dynamic> row) {
    return (row['refunds'] as List? ?? [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .where((refund) => refund['extra_work_id'] == null)
        .toList();
  }

  Widget refundSection(List<Map<String, dynamic>> refunds) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: pale,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.account_balance_wallet_outlined, color: accent, size: 19),
              SizedBox(width: 7),
              Text(AirwayText.tr('Refund updates', 'रिफंड अपडेट'), style: TextStyle(fontWeight: FontWeight.w900, color: ink)),
            ],
          ),
          const SizedBox(height: 9),
          for (var index = 0; index < refunds.length; index++) ...[
            if (index > 0) const Divider(height: 16, color: line),
            _refundRow(refunds[index]),
          ],
        ],
      ),
    );
  }

  Widget _refundRow(Map<String, dynamic> refund) => RefundRecord(refund,
      onConfirm: _busy ? null : _confirmReceipt, onSupport: _busy ? null : _refundHelp);

}

class DateFormatForOrder {
  static String format(String value) {
    final parsed = DateTime.tryParse(value);
    if (parsed == null) return value;
    final local = parsed.toLocal();
    final month = local.month.toString().padLeft(2, '0');
    final day = local.day.toString().padLeft(2, '0');
    final hour = (local.hour % 12 == 0 ? 12 : local.hour % 12).toString().padLeft(2, '0');
    final minute = local.minute.toString().padLeft(2, '0');
    return day + '/' + month + '/' + local.year.toString() + ' • ' + hour + ':' + minute + (local.hour >= 12 ? ' PM' : ' AM');
  }
}
