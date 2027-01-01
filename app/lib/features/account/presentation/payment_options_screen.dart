import 'package:flutter/material.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/features/booking/data/booking_api.dart';
import 'package:airway/features/booking/presentation/customer_order_screen.dart';
import 'package:airway/features/payment/data/customer_money.dart';
import 'package:airway/features/wallet/presentation/wallet_screen.dart';
import 'package:airway/core/widgets/customer_ui.dart';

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
  int _loadVersion = 0;
  final search = TextEditingController();

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }


  @override
  void initState() {
    super.initState();
    refresh();
  }

  Future<void> refresh() async {
    final version = ++_loadVersion;
    try {
      final data = await BookingApi.listOrders();
      if (!mounted || version != _loadVersion) return;
      setState(() { orders = data; loading = false; failed = false; });
    } catch (_) {
      if (mounted && version == _loadVersion) setState(() { loading = false; failed = true; });
    }
  }

  Future<void> open(Widget page) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => page));
    if (mounted) await refresh();
  }

  bool matches(Map<String, dynamic> order, int tab) {
    final m = moneySummary(order);
    return switch (tab) {
      1 => paise(m['due_now']) > 0,
      2 => hasRefund(m),
      3 => moneyRows(order['campaigns']).isNotEmpty,
      4 => paise(m['cash_pending']) > 0,
      _ => true,
    };
  }

  Widget total(String label, int amount, int tab) => Semantics(
    button: true, selected: filter == tab,
    child: AnimatedContainer(duration: CustomerUi.motion(context), curve: Curves.easeOutCubic,
      decoration: BoxDecoration(color: filter == tab ? Colors.white : Colors.transparent,
        borderRadius: BorderRadius.circular(13)),
      child: Material(type: MaterialType.transparency, child: InkWell(
        borderRadius: BorderRadius.circular(13),
        onTap: () {
          FocusScope.of(context).unfocus();
          setState(() { search.clear(); filter = filter == tab ? 0 : tab; });
        },
        child: Padding(padding: const EdgeInsets.all(11), child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Expanded(child: Text(label, style: CustomerUi.detail.copyWith(color: CustomerUi.ink))),
              const Icon(Icons.arrow_forward_ios_rounded, size: 12, color: green),
            ]),
            const SizedBox(height: 5),
            Align(alignment: Alignment.centerLeft, child: FittedBox(fit: BoxFit.scaleDown,
              child: Text('₹${decimalAmount(amount)}', style: CustomerUi.page.copyWith(color: green)))),
          ],
        )),
      )),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final labels = [
      AirwayText.tr('All', 'सभी'), AirwayText.tr('Due now', 'अभी देय'),
      AirwayText.tr('Refunds', 'रिफ़ंड'), AirwayText.tr('Offers', 'ऑफ़र'),
      AirwayText.tr('Cash review', 'नकद पुष्टि'),
    ];
    final query = search.text.trim().toLowerCase();
    final found = orders.where((o) => matchesPaymentSearch(o, query)).toList();
    final shown = found.where((o) => matches(o, filter)).toList();
    final counts = List.generate(labels.length, (i) => found.where((o) => matches(o, i)).length);
    final cashCount = orders.where((o) => matches(o, 4)).length;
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
      backgroundColor: CustomerUi.soft,
      appBar: CustomerUi.bar(AirwayText.tr('Payments & refunds', 'भुगतान और रिफ़ंड')),
      body: SafeArea(top: false, child: CustomerUi.frame(RefreshIndicator(onRefresh: refresh, child: ListView.builder(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        itemCount: (loading || failed || shown.isEmpty) ? 2 : shown.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (!loading && !failed && orders.isNotEmpty) Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(color: AirwayColors.primarySoft, borderRadius: BorderRadius.circular(16)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                LayoutBuilder(builder: (context, box) {
                  final amounts = [
                    total(AirwayText.tr('Total due now', 'अभी कुल देय'), due, 1),
                    total(AirwayText.tr('Refunds pending', 'रिफ़ंड बाकी'), pending, 2),
                  ];
                  return box.maxWidth < 300 || MediaQuery.textScalerOf(context).scale(14) > 18
                      ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: amounts)
                      : Row(children: [
                          Expanded(child: amounts.first),
                          Container(width: 1, height: 38, color: CustomerUi.line),
                          Expanded(child: amounts.last),
                        ]);
                }),
                if (review > 0)
                  Padding(padding: const EdgeInsets.fromLTRB(10, 0, 10, 6), child: Text(
                    AirwayText.tr('Refunds under review · $review orders', 'रिफ़ंड की जाँच · $review ऑर्डर'),
                    style: detail.copyWith(color: AirwayColors.ink))),
                if (cashCount > 0) TextButton.icon(
                  icon: const Icon(Icons.payments_outlined, size: 17),
                  onPressed: () => setState(() { search.clear(); filter = 4; }),
                  label: Text(AirwayText.tr('Review cash payments ($cashCount)', 'नकद भुगतान जाँचें ($cashCount)')),
                ),
              ]),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.account_balance_wallet_outlined, color: green),
              title: Text(AirwayText.tr('AIRway wallet', 'AIRway वॉलेट'), style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
              subtitle: Text(AirwayText.tr('Final balances only · No cash withdrawals', 'सिर्फ़ अंतिम भुगतान के लिए · नकद निकासी नहीं'), style: detail),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => open(const WalletScreen()),
            ),
            if (!failed && !loading && orders.isNotEmpty)
              Padding(padding: const EdgeInsets.only(bottom: 8), child: TextField(
                controller: search, onChanged: (_) => setState(() {}),
                textInputAction: TextInputAction.search,
                style: const TextStyle(fontSize: 14),
                decoration: InputDecoration(
                  isDense: true, filled: true, fillColor: AirwayColors.surfaceVariant,
                  prefixIcon: const Icon(Icons.search_rounded, size: 21),
                  hintText: AirwayText.tr('Order number, service or offer', 'ऑर्डर नंबर, सेवा या ऑफ़र'),
                  hintStyle: detail.copyWith(fontSize: 13),
                  border: OutlineInputBorder(borderSide: BorderSide.none, borderRadius: BorderRadius.circular(14)),
                  suffixIcon: search.text.isEmpty ? null : IconButton(
                    tooltip: AirwayText.tr('Clear search', 'खोज हटाएँ'),
                    onPressed: () => setState(() => search.clear()), icon: const Icon(Icons.close, size: 18)),
                ),
              )),
            if (!failed && !loading) SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: [
                for (var i = 0; i < labels.length; i++) Padding(
                  padding: const EdgeInsets.only(right: 7, bottom: 6),
                  child: ChoiceChip(label: Text('${labels[i]} · ${counts[i]}', style: const TextStyle(fontSize: 12)),
                    selected: filter == i, showCheckmark: false,
                    selectedColor: AirwayColors.primarySoft, onSelected: (_) => setState(() => filter = i)),
                ),
              ]),
            ),
          ]);
          if (loading) return const Center(child: CircularProgressIndicator());
          if (failed) return Center(child: TextButton(onPressed: refresh, child: Text(AirwayText.tr('Could not load payments. Retry', 'भुगतान जानकारी नहीं मिली। फिर कोशिश करें'))));
          if (shown.isEmpty) return Padding(padding: const EdgeInsets.symmetric(vertical: 24),
            child: Text(query.isNotEmpty
                ? AirwayText.tr('No matching orders in this filter.', 'इस फ़िल्टर में कोई ऑर्डर नहीं मिला।')
                : ['Your orders will appear here.', 'Nothing due now.', 'No refunds yet.', 'Offers will appear here.', 'No cash payments to review.'][filter],
                textAlign: TextAlign.center, style: detail));
          return orderTile(shown[index - 1]);
        },
      )))),
    );
  }

  Widget orderTile(Map<String, dynamic> order) {
    final id = int.tryParse(order['id'].toString());
    final m = moneySummary(order);
    final services = moneyRows(order['items'])
        .map((row) => row['service_title'] ?? row['service']?['service_title']).whereType<String>().join(' · ');
    return Padding(padding: const EdgeInsets.only(bottom: 10), child: Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(side: const BorderSide(color: AirwayColors.border), borderRadius: BorderRadius.circular(14)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: id == null ? null : () => open(CustomerOrderScreen(orderId: id, openPayments: true)),
        child: Padding(padding: const EdgeInsets.all(14), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text('Order #$id · ${moneyDate(order['created_at'])}', style: detail)),
            const Icon(Icons.chevron_right, size: 20, color: secondary),
          ]),
          Text(services, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          Row(children: [
            Icon(paise(m['cash_pending']) > 0 ? Icons.payments_outlined
                : m['fully_paid'] == true ? Icons.check_circle_outline : Icons.receipt_long_outlined,
                color: green, size: 17),
            const SizedBox(width: 6),
            Expanded(child: Text(paymentSummary(order),
                style: const TextStyle(color: green, fontWeight: FontWeight.w700, fontSize: 14))),
          ]),
          if (paise(m['cash_pending']) > 0 && paise(m['due_now']) > 0)
            Text(AirwayText.tr('Review cash · ${rupees(m['cash_pending'])}', 'नकद जाँचें · ${rupees(m['cash_pending'])}'),
                style: detail.copyWith(color: green)),
          if (m.isNotEmpty) Text('Net paid ${rupees(m['net_paid'])} · Order total ${rupees(order['total_amount'])}', style: detail),
          if (hasRefund(m)) Text(refundSummary(m), style: detail),
          if (paise(m['wallet_held']) > 0) Text('Wallet on hold ${rupees(m['wallet_held'])}', style: detail),
          for (final offer in moneyRows(order['campaigns'])) Text(offerLine(offer), style: detail.copyWith(color: green)),
        ])),
      ),
    ));
  }
}
