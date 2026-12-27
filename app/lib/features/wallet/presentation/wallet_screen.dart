import 'package:flutter/material.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/features/wallet/data/wallet_api.dart';
import 'package:airway/features/wallet/data/wallet_models.dart';
import 'package:airway/features/payment/data/customer_money.dart';
import 'package:razorpay_flutter/razorpay_flutter.dart';
import 'package:airway/features/wallet/wallet_policy.dart';

class WalletScreen extends StatefulWidget {
  const WalletScreen({super.key});

  @override
  State<WalletScreen> createState() => _WalletScreenState();
}

class _WalletScreenState extends State<WalletScreen> {
  WalletModel? _wallet;
  List<WalletTransactionModel> _transactions = [];
  bool _loading = true;
  Razorpay? _gateway;
  bool _busy = false;
  bool _confirming = false;
  bool _loadFailed = false;

  @override
  void dispose() {
    _gateway?.clear();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (mounted) setState(() => _loading = true);
    try {
      final balance = await WalletApi.fetchBalance();
      final tx = await WalletApi.fetchTransactions();
      if (mounted) {
        setState(() {
          _wallet = balance;
          _transactions = tx;
          _loadFailed = false;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() { _loading = false; _loadFailed = true; });
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AirwayText.tr('Could not load wallet.', 'वॉलेट लोड नहीं हो सका।'))));
      }
    }
  }

  Future<void> _showTopUpDialog({WalletTransactionModel? previous}) async {
    if (_busy) return;
    int? selected = previous == null ? null : paise(previous.amount.toStringAsFixed(2));
    var typed = '';
    final confirmed = await showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, update) {
        final value = selected ?? parsePaise(typed);
        final amountPaise = value ?? 0;
        final valid = amountPaise > 0 && amountPaise <= 999999999999;
        return AlertDialog(
          scrollable: true,
          title: Text(previous == null ? AirwayText.tr('Add money', 'पैसे जोड़ें') : 'Resume top-up #${previous.id}'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (previous == null) ...[
              Wrap(spacing: 6, children: [
                for (final amount in [100, 200, 500, 1000]) ChoiceChip(
                  label: Text('₹$amount'), selected: selected == amount * 100,
                  onSelected: (enabled) => update(() {
                    selected = enabled ? amount * 100 : null;
                    typed = '';
                  }),
                ),
              ]),
              const SizedBox(height: 10),
              TextField(
                key: ValueKey(selected), keyboardType: const TextInputType.numberWithOptions(decimal: true),
                enabled: selected == null,
                onChanged: (text) => update(() => typed = text),
                decoration: InputDecoration(
                  labelText: selected == null ? 'Custom amount' : 'Deselect amount to edit',
                  prefixText: '₹ ', border: const OutlineInputBorder(),
                  errorText: typed.isNotEmpty && !valid ? 'Enter a positive amount with up to 2 decimals.' : null,
                  errorMaxLines: 2,
                ),
              ),
            ] else
              const Text('If you were already debited, wait for confirmation. Continue only if you did not pay.'),
            const SizedBox(height: 12),
            Text(WalletPolicy.use, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            const SizedBox(height: 5),
            Text(WalletPolicy.noCash, style: const TextStyle(fontSize: 12, height: 1.4)),
            const SizedBox(height: 5),
            Text(AirwayText.tr('Credits appear after payment verification.', 'भुगतान की पुष्टि के बाद पैसे जुड़ेंगे।'),
                style: const TextStyle(fontSize: 12, color: AirwayColors.textSecondary)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(AirwayText.tr('Cancel', 'रद्द करें'))),
            FilledButton(
              onPressed: valid ? () => Navigator.pop(ctx, value) : null,
              child: Text(valid ? 'Continue · ₹${decimalAmount(amountPaise)}' : 'Continue'),
            ),
          ],
        );
      }),
    );
    if (confirmed == null || !mounted || _busy) return;
    setState(() => _busy = true);
    try {
      final data = await WalletApi.startTopUp(amount: decimalAmount(confirmed), resumeId: previous?.id);
      if (!mounted) return;
      final id = data['id'];
      final order = data['order_id']?.toString() ?? '';
      final key = data['key_id']?.toString() ?? '';
      if (id is! int || order.isEmpty || key.isEmpty || data['currency'] != 'INR' ||
          data['amount_paise'] != confirmed || (previous != null && previous.id != id)) {
        throw const FormatException('Invalid wallet checkout details');
      }
      final gateway = Razorpay();
      _gateway = gateway;
      gateway.on(Razorpay.EVENT_PAYMENT_SUCCESS, (PaymentSuccessResponse result) async {
        if (!mounted || _gateway != gateway || _confirming) return;
        _confirming = true;
        final paymentId = result.paymentId;
        final signature = result.signature;
        try {
          if (order != result.orderId || paymentId == null || signature == null) {
            throw const FormatException('Missing confirmation');
          }
          final entry = await WalletApi.confirmTopUp(transactionId: id,
              razorpayPaymentId: paymentId, razorpayOrderId: order, razorpaySignature: signature);
          if (entry.status != 'completed') throw const FormatException('Awaiting confirmation');
          _finishTopUp('₹${decimalAmount(confirmed)} added to your wallet.');
        } catch (_) {
          _finishTopUp('Top-up not confirmed yet. If debited, refresh your wallet before paying again.');
        }
      });
      gateway.on(Razorpay.EVENT_PAYMENT_ERROR, (PaymentFailureResponse _) {
        if (_gateway == gateway && !_confirming) {
          _finishTopUp('Top-up not confirmed. Check the pending entry in your wallet.');
        }
      });
      gateway.on(Razorpay.EVENT_EXTERNAL_WALLET, (ExternalWalletResponse _) {
        if (_gateway == gateway && !_confirming) _finishTopUp('Refresh your wallet to check the payment status.');
      });
      gateway.open({
        'key': key, 'order_id': order, 'amount': confirmed, 'currency': 'INR',
        'name': 'AIRway', 'description': 'Wallet top-up #$id', 'theme': {'color': '#075B43'},
      });
    } catch (_) {
      _finishTopUp('Could not open checkout. Refresh to check for an existing top-up.');
    }
  }

  void _finishTopUp(String message) {
    if (!mounted) return;
    _gateway?.clear();
    _gateway = null;
    _confirming = false;
    setState(() => _busy = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(AirwayText.tr('AIRway Wallet', 'AIRway वॉलेट'))),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
        : _loadFailed
        ? Center(child: TextButton(onPressed: _load, child: const Text('Refresh wallet')))
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(16),
                children: [
                  _BalanceCard(balance: _wallet?.balance ?? 0, pending: _wallet?.pendingBalance ?? 0),
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AirwayColors.primarySoft,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Icon(Icons.info_outline_rounded, color: AirwayColors.primary, size: 18),
                      const SizedBox(width: 10),
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(WalletPolicy.use, style: const TextStyle(
                            color: AirwayColors.primary, fontWeight: FontWeight.w700, fontSize: 13, height: 1.35)),
                        const SizedBox(height: 5),
                        Text(WalletPolicy.noCash, style: const TextStyle(
                            color: AirwayColors.textSecondary, fontSize: 12, height: 1.45)),
                      ])),
                    ]),
                  ),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: _busy ? null : () => _showTopUpDialog(),
                    icon: const Icon(Icons.add_circle_outlined),
                    label: Text(AirwayText.tr('Add money', 'पैसे जोड़ें')),
                  ),
                  const SizedBox(height: 24),
                  Text(AirwayText.tr('Transaction history', 'लेन-देन का इतिहास'), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 8),
                  if (_transactions.isEmpty)
                    Text(AirwayText.tr('No transactions yet.', 'अभी कोई लेन-देन नहीं हुआ है।')),
                  for (final t in _transactions) ...[
                    _TransactionTile(tx: t),
                    if (t.type == 'credit' && t.status == 'pending' && t.referenceId.startsWith('order_'))
                      Align(alignment: Alignment.centerRight, child: TextButton(
                        onPressed: _busy ? null : () => _showTopUpDialog(previous: t),
                        child: const Text('Resume top-up'),
                      )),
                  ],
                ],
              ),
            ),
    );
  }
}

class _BalanceCard extends StatelessWidget {
  final double balance;
  final double pending;
  const _BalanceCard({required this.balance, required this.pending});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: AirwayColors.primaryGradient,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(AirwayText.tr('Available for final balances', 'अंतिम भुगतान के लिए उपलब्ध'),
              style: const TextStyle(color: Colors.white70, fontSize: 13)),
        const SizedBox(height: 6),
          Text('₹${balance.toStringAsFixed(2)}', style: const TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.w800)),
        const SizedBox(height: 12),
          if (pending > 0) Text(AirwayText.tr('On hold · ₹${pending.toStringAsFixed(2)}', 'होल्ड पर · ₹${pending.toStringAsFixed(2)}'),
              style: const TextStyle(color: Colors.white70, fontSize: 12)),
      ]),
    );
  }
}

class _TransactionTile extends StatelessWidget {
  final WalletTransactionModel tx;
  const _TransactionTile({required this.tx});

  @override
  Widget build(BuildContext context) {
    final isCredit = tx.type == 'credit' || tx.type == 'refund' || tx.type == 'cashback' || tx.type == 'promotional_credit';
    final settled = tx.status == 'completed';
    final sign = !settled ? '' : isCredit ? '+' : '−';
    final color = !settled ? AirwayColors.textSecondary : isCredit ? AirwayColors.success : AirwayColors.error;
    return Card(
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: color.withAlpha(20),
          child: Icon(!settled ? Icons.info_outline : isCredit ? Icons.arrow_downward : Icons.arrow_upward, color: color, size: 20),
        ),
        title: Wrap(alignment: WrapAlignment.spaceBetween, spacing: 6, children: [
          Text(tx.typeDisplay, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
          Text('$sign₹${tx.amount.toStringAsFixed(2)}', style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 14)),
        ]),
        subtitle: Text([
          if (tx.type == 'debit' && tx.referenceId.startsWith('payment:') && settled)
            'Payment from wallet'
          else if (tx.type == 'credit' && tx.referenceId.startsWith('order_') && settled)
            'Wallet top-up'
          else if (tx.description.trim().isNotEmpty)
            tx.description,
          [tx.statusDisplay.isEmpty ? tx.status : tx.statusDisplay, moneyDate(tx.createdAt)].where((s) => s.isNotEmpty).join(' · '),
          'Entry #${tx.id}${tx.referenceId.isEmpty ? '' : ' · ${tx.referenceId}'}',
        ].join('\n'), style: const TextStyle(fontSize: 12, color: AirwayColors.textSecondary)),
      ),
    );
  }
}
