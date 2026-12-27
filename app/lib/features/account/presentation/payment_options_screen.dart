import 'package:flutter/material.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/features/booking/data/booking_api.dart';
import 'package:airway/features/booking/presentation/customer_order_screen.dart';
import 'package:airway/features/payment/data/customer_money.dart';
import 'package:airway/features/wallet/presentation/wallet_screen.dart';

class PaymentOptionsScreen extends StatefulWidget {
  const PaymentOptionsScreen({super.key});

  @override
  State<PaymentOptionsScreen> createState() => _PaymentOptionsScreenState();
}

class _PaymentOptionsScreenState extends State<PaymentOptionsScreen> {
  static const green = AirwayColors.primary;
  static const secondary = AirwayColors.textSecondary;
  static const detail = TextStyle(color: secondary, fontSize: 12, height: 1.5);
  List<Map<String, dynamic>> orders = [];
  bool loading = true;
  bool failed = false;
  int filter = 0;

  @override
  void initState() {
    super.initState();
    refresh();
  }

  Future<void> refresh() async {
    try {
      final data = await BookingApi.listOrders();
      if (!mounted) return;
      setState(() { orders = data; loading = false; failed = false; });
    } catch (_) {
      if (mounted) setState(() { loading = false; failed = true; });
    }
  }

  Future<void> open(Widget page) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => page));
    if (mounted) await refresh();
  }

  bool matches(Map<String, dynamic> order) {
    final m = moneySummary(order);
    return switch (filter) {
      1 => paise(m['due_now']) > 0,
      2 => hasRefund(m),
      3 => moneyRows(order['campaigns']).isNotEmpty,
      _ => true,
    };
  }

  @override
  Widget build(BuildContext context) {
    final labels = [
      AirwayText.tr('All', 'सभी'), AirwayText.tr('Due now', 'अभी देय'),
      AirwayText.tr('Refunds', 'रिफ़ंड'), AirwayText.tr('Offers', 'ऑफ़र'),
    ];
    final shown = orders.where(matches).toList();
    final due = orders.fold<int>(0, (n, order) => n + paise(moneySummary(order)['due_now']));
    final pending = orders.fold<int>(0, (n, order) {
      final m = moneySummary(order);
      return n + paise(m['refund_pending']) + paise(m['reversal_pending']);
    });
    final review = orders.where((order) {
      final m = moneySummary(order);
      return paise(m['refund_review']) + paise(m['reversal_review']) > 0;
    }).length;
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(title: Text(AirwayText.tr('Payments & refunds', 'भुगतान और रिफ़ंड'),
        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 18))),
      body: SafeArea(child: RefreshIndicator(onRefresh: refresh, child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        itemCount: (loading || failed || shown.isEmpty) ? 2 : shown.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (!loading && !failed && orders.isNotEmpty) Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(color: AirwayColors.primarySoft, borderRadius: BorderRadius.circular(16)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(AirwayText.tr('Due now', 'अभी देय'), style: detail),
                Text('₹${decimalAmount(due)}', style: const TextStyle(fontSize: 24, color: green, fontWeight: FontWeight.w800)),
                if (pending > 0) Text('Refunds & reversals pending  ₹${decimalAmount(pending)}', style: detail),
                if (review > 0) Text('Refund review needed on $review order(s)', style: detail),
                const SizedBox(height: 6),
                const Text('Open an order to pay, track a refund or share its statement.', style: detail),
              ]),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.account_balance_wallet_outlined, color: green),
              title: const Text('AIRway wallet', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
              subtitle: Text(AirwayText.tr('Final balances only · No cash withdrawals', 'सिर्फ़ अंतिम भुगतान के लिए · नकद निकासी नहीं'), style: detail),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => open(const WalletScreen()),
            ),
            if (!failed && !loading) SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: [
                for (var i = 0; i < labels.length; i++) Padding(
                  padding: const EdgeInsets.only(right: 7, bottom: 6),
                  child: ChoiceChip(label: Text(labels[i]), selected: filter == i, showCheckmark: false,
                    selectedColor: AirwayColors.primarySoft, onSelected: (_) => setState(() => filter = i)),
                ),
              ]),
            ),
          ]);
          if (loading) return const Center(child: CircularProgressIndicator());
          if (failed) return Center(child: TextButton(onPressed: refresh, child: const Text('Could not load payments. Retry')));
          if (shown.isEmpty) return Padding(padding: const EdgeInsets.symmetric(vertical: 24),
            child: Text(['Your orders will appear here.', 'Nothing due now.', 'No refunds yet.', 'Orders with reserved or applied offers will appear here.'][filter],
                textAlign: TextAlign.center, style: detail));
          return orderTile(shown[index - 1]);
        },
      ))),
    );
  }

  Widget orderTile(Map<String, dynamic> order) {
    final id = int.tryParse(order['id'].toString());
    final m = moneySummary(order);
    final services = moneyRows(order['items']).map((row) => row['service_title']).whereType<String>().join(' · ');
    return Padding(padding: const EdgeInsets.only(bottom: 10), child: Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(side: const BorderSide(color: AirwayColors.border), borderRadius: BorderRadius.circular(14)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: id == null ? null : () => open(CustomerOrderScreen(orderId: id)),
        child: Padding(padding: const EdgeInsets.all(14), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text('Order #$id · ${moneyDate(order['created_at'])}', style: detail)),
            const Icon(Icons.chevron_right, size: 20, color: secondary),
          ]),
          Text(services, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          Text(paymentSummary(order), style: const TextStyle(color: green, fontWeight: FontWeight.w700, fontSize: 14)),
          if (m.isNotEmpty) Text('Net paid ${rupees(m['net_paid'])} · Order total ${rupees(order['total_amount'])}', style: detail),
          if (hasRefund(m)) Text(refundSummary(m), style: detail),
          if (paise(m['wallet_held']) > 0) Text('Wallet on hold ${rupees(m['wallet_held'])}', style: detail),
          for (final offer in moneyRows(order['campaigns'])) Text(offerLine(offer), style: detail.copyWith(color: green)),
        ])),
      ),
    ));
  }
}
