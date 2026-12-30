import 'dart:math';
import 'package:airway/core/widgets/customer_ui.dart';
import 'package:airway/features/payment/data/customer_money.dart';
import 'package:airway/features/booking/data/booking_api.dart';
import 'package:flutter/material.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/theme/airway_colors.dart';

class HelpSupportScreen extends StatelessWidget {
  final bool workerMode;
  final VoidCallback? onPrimaryAction;
  final VoidCallback? onSecondaryAction;

  const HelpSupportScreen({
    super.key,
    this.workerMode = false,
    this.onPrimaryAction,
    this.onSecondaryAction,
  });

  @override
  Widget build(BuildContext context) {
    final primaryLabel = workerMode ? 'Open jobs' : 'Open my bookings';
    final secondaryLabel = workerMode ? 'View earnings' : 'Payments & refunds';
    final questions = workerMode
        ? const [
            (
              'Where do new job requests appear?',
              'New requests appear in the Jobs tab and may also arrive as push notifications when enabled. Review the service, time, location and expiry before accepting.',
            ),
            (
              'When are earnings shown?',
              'The Earnings tab displays records returned by AIRway. A recorded earning and a completed bank/UPI payout are not necessarily the same event.',
            ),
            (
              'How do I update my worker details?',
              'Open Profile and use Edit profile details. Changes to verification documents or profile photos may require admin review.',
            ),
            (
              'Why am I not receiving job alerts?',
              'Check that you are online, your service areas and schedule are correct, and push notifications are allowed for AIRway in your phone settings.',
            ),
          ]
        : const [
            (
              'Where can I track a service?',
              'Open My Bookings and select the relevant booking to review its current status and available tracking details.',
            ),
            (
              'Where can I check a payment?',
              'Open Payments & refunds in your account to view verified payments, refunds and order statements.',
            ),
            (
              'When can I use my wallet?',
              'Pay the advance online. At the final balance step, choose the wallet amount and pay any remainder online. For a ₹1,000 order with a 30% advance, pay ₹300 online. You can use up to ₹700 from your wallet for the balance.',
            ),
            (
              'Can I withdraw my wallet balance?',
              'Wallet funds, including top-ups, rewards and wallet refunds, can only pay for final service balances. Cash withdrawals and transfers are unavailable. Eligible online refunds go back to the original payment method.',
            ),
            (
              'How do I change my service address?',
              'Open Profile, choose Manage addresses, and add, edit or select a saved address. Confirm the map pin before saving.',
            ),
            (
              'What if a professional has not been assigned yet?',
              'The booking remains visible in My Bookings. Check its current status there; the notification inbox is reserved for meaningful alerts rather than live dispatch progress.',
            ),
          ];

    return Scaffold(
      appBar: AppBar(title: Text(AirwayText.tr('Help & support', 'सहायता और सपोर्ट'))),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: AirwayColors.primary.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Row(
              children: [
                const Icon(Icons.support_agent_rounded, size: 38, color: AirwayColors.primary),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    workerMode
                        ? 'Help with job offers, work profile and earnings'
                        : 'Help with bookings, addresses and payments',
                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Text(AirwayText.tr('Common questions', 'आम सवाल'), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          for (final item in questions)
            Card(
              child: ExpansionTile(
                title: Text(item.$1, style: const TextStyle(fontWeight: FontWeight.w700)),
                childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                expandedCrossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.$2, style: const TextStyle(color: AirwayColors.textSecondary, height: 1.45)),
                ],
              ),
            ),
          const SizedBox(height: 18),
          if (onPrimaryAction != null)
            OutlinedButton.icon(
              onPressed: () {
                Navigator.of(context).pop();
                onPrimaryAction?.call();
              },
              icon: Icon(workerMode ? Icons.work_outline_rounded : Icons.calendar_month_outlined),
              label: Text(primaryLabel),
            ),
          if (onSecondaryAction != null) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () {
                Navigator.of(context).pop();
                onSecondaryAction?.call();
              },
              icon: Icon(workerMode ? Icons.account_balance_wallet_outlined : Icons.payments_outlined),
              label: Text(secondaryLabel),
            ),
          ],
          const SizedBox(height: 12),
          const _SupportRequests(),
        ],
      ),
    );
  }
}

Future<void> showBookingEnquiry(BuildContext context, int orderId) {
  final t = AirwayText.tr;
  return showModalBottomSheet<void>(
    context: context, isScrollControlled: true, useSafeArea: true,
    backgroundColor: Colors.white, showDragHandle: true,
    builder: (sheet) => SafeArea(top: false, child: Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(sheet).bottom),
      child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text(t('Help with order #$orderId', 'ऑर्डर #$orderId में मदद'),
                style: CustomerUi.page)),
            IconButton(tooltip: t('Close', 'बंद करें'), onPressed: () => Navigator.pop(sheet),
                icon: const Icon(Icons.close_rounded)),
          ]),
          Text(t('Your order number is attached. Ask about the visit, payment or refund. Keep OTPs and payment details private.',
              'ऑर्डर नंबर जुड़ा है। विज़िट, भुगतान या रिफ़ंड के बारे में पूछें। OTP और बैंक की जानकारी न भेजें।'),
              style: CustomerUi.detail),
          const SizedBox(height: 16),
          _SupportRequests(orderId: orderId),
        ])),
    )),
  );
}

class _SupportRequests extends StatefulWidget {
  const _SupportRequests({this.orderId});
  final int? orderId;

  @override
  State<_SupportRequests> createState() => _SupportRequestsState();
}

class _SupportRequestsState extends State<_SupportRequests> {
  final message = TextEditingController();
  String get prefix => widget.orderId == null ? '' : '[Order #${widget.orderId}] ';
  bool sent = false;
  late Future<dynamic> tickets;
  bool sending = false;
  String? error;
  String? lastMessage;
  String? requestId;

  @override
  void initState() {
    super.initState();
    tickets = BookingApi.request('/api/v1/auth/support/');
  }

  @override
  void dispose() {
    message.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    if (sending || message.text.trim().isEmpty) return;
    final body = '$prefix${message.text.trim()}';
    if (body != lastMessage) {
      final random = Random.secure();
      requestId = List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
      lastMessage = body;
    }
    setState(() { sending = true; error = null; sent = false; });
    try {
      await BookingApi.request('/api/v1/auth/support/', method: 'POST',
          data: {'message': body, 'request_id': requestId});
      if (!mounted) return;
      FocusScope.of(context).unfocus();
      message.clear();
      sent = true;
      lastMessage = null;
      setState(() => tickets = BookingApi.request('/api/v1/auth/support/'));
    } catch (e) {
      if (mounted) {
        setState(() => error = AirwayText.tr(
            'Could not send your request. Please try again.', 'अनुरोध नहीं भेजा जा सका। फिर कोशिश करें।'));
      }
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      TextField(controller: message, enabled: !sending, maxLength: 2000 - prefix.length,
        minLines: 2, maxLines: 4, textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(
          hintText: t('How can we help?', 'हम कैसे मदद कर सकते हैं?'),
          filled: true, fillColor: CustomerUi.soft,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
          errorText: error, errorMaxLines: 3,
        )),
      ValueListenableBuilder<TextEditingValue>(valueListenable: message, builder: (_, value, _) =>
        FilledButton.icon(style: CustomerUi.primary,
          onPressed: sending || value.text.trim().isEmpty ? null : submit,
          icon: const Icon(Icons.send_outlined, size: 17),
          label: Text(sending ? t('Sending…', 'भेज रहे हैं…') : t('Send enquiry', 'सवाल भेजें')))),
      if (sent) Semantics(liveRegion: true, child: Padding(padding: const EdgeInsets.only(top: 10),
        child: Text(t('Sent. You can check the reply here.', 'भेज दिया। जवाब यहीं देख सकते हैं।'),
            style: CustomerUi.action))),
      const SizedBox(height: 12),
      Row(children: [
        Expanded(child: Text(t('Your enquiries', 'आपके सवाल'), style: CustomerUi.title)),
        IconButton(tooltip: t('Refresh', 'रीफ़्रेश करें'), icon: const Icon(Icons.refresh_rounded),
            onPressed: () => setState(() => tickets = BookingApi.request('/api/v1/auth/support/'))),
      ]),
      FutureBuilder<dynamic>(future: tickets, builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Text(t('Could not load enquiries. Tap refresh.',
              'सवाल लोड नहीं हुए। रीफ़्रेश करें।'), style: CustomerUi.detail);
        }
        if (!snapshot.hasData) return const LinearProgressIndicator();
        final rows = moneyRows(snapshot.data).where((row) => row['message'].toString().startsWith(prefix));
        if (rows.isEmpty) return Text(t('No enquiries yet.', 'अभी कोई सवाल नहीं है।'), style: CustomerUi.detail);
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (final row in rows)
            Padding(padding: const EdgeInsets.only(bottom: 10), child: CustomerPanel(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('#${row['id']} · ${switch (row['status']) {
                  'resolved' => t('Resolved', 'हल हुआ'),
                  'in_review' => t('In review', 'समीक्षा जारी है'),
                  _ => t('Open', 'खुला है'),
                }}', style: CustomerUi.action),
                if (row['created_at'] != null) Text(moneyDate(row['created_at']), style: CustomerUi.detail),
                const SizedBox(height: 5),
                Text(row['message'].toString().substring(prefix.length), style: CustomerUi.title),
                if (row['response']?.toString().trim().isNotEmpty == true) ...[
                  const Divider(height: 18),
                  Text(row['response'].toString(), style: CustomerUi.detail.copyWith(color: CustomerUi.ink)),
                ],
              ]))),
        ]);
      }),
    ]);
  }
}
