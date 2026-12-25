import 'package:flutter/material.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/features/wallet/data/wallet_api.dart';
import 'package:airway/features/wallet/data/wallet_models.dart';

class WalletScreen extends StatefulWidget {
  const WalletScreen({super.key});

  @override
  State<WalletScreen> createState() => _WalletScreenState();
}

class _WalletScreenState extends State<WalletScreen> {
  WalletModel? _wallet;
  List<WalletTransactionModel> _transactions = [];
  bool _loading = true;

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
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AirwayText.tr('Could not load wallet.', 'वॉलेट लोड नहीं हो सका।'))));
      }
    }
  }

  Future<void> _showTopUpDialog() async {
    final amounts = [100.0, 200.0, 500.0, 1000.0];
    double? selected;
    final customController = TextEditingController();
    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          title: Text(AirwayText.tr('Add money to wallet', 'वॉलेट में पैसे जोड़ें')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Wrap(spacing: 8, runSpacing: 8, children: amounts.map((v) {
                return ChoiceChip(
                  label: Text('Rs ${v.toStringAsFixed(0)}'),
                  selected: selected == v,
                  onSelected: (enabled) => setDialog(() {
                    selected = enabled ? v : null;
                    if (enabled) customController.clear();
                  }),
                );
              }).toList()),
              const SizedBox(height: 12),
              TextField(
                controller: customController,
                onChanged: (_) {
                  if (selected != null) setDialog(() => selected = null);
                },
                decoration: InputDecoration(labelText: AirwayText.tr('Or enter custom amount', 'या अपनी राशि दर्ज करें')),
                style: const TextStyle(),
                keyboardType: TextInputType.number,
                enabled: true,
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(AirwayText.tr('Cancel', 'रद्द करें'))),
            TextButton(
              onPressed: () async {
                final amount = selected ?? double.tryParse(customController.text);
                if (amount == null || amount <= 0) return;
                Navigator.pop(ctx);
                try {
                  await WalletApi.topUp(amount: amount);
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AirwayText.tr('Top-up request submitted.', 'वॉलेट में पैसे जोड़ने का अनुरोध भेज दिया गया।'))));
                    _load();
                  }
                } catch (e) {
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
                  }
                }
              },
              child: Text(AirwayText.tr('Confirm', 'पुष्टि करें')),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(AirwayText.tr('AIRway Wallet', 'AIRway वॉलेट'))),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  _BalanceCard(balance: _wallet?.balance ?? 0, pending: _wallet?.pendingBalance ?? 0),
                  const SizedBox(height: 10),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      AirwayText.tr(
                        'Promotional credits can be used only for future AIRway bookings. They cannot be withdrawn or transferred.',
                        'प्रमोशनल क्रेडिट केवल भविष्य की AIRway बुकिंग में इस्तेमाल हो सकता है। इसे निकाला या ट्रांसफर नहीं किया जा सकता।',
                      ),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: _showTopUpDialog,
                    icon: const Icon(Icons.add_circle_outlined),
                    label: Text(AirwayText.tr('Add money', 'पैसे जोड़ें')),
                  ),
                  const SizedBox(height: 24),
                  Text(AirwayText.tr('Transaction history', 'लेन-देन का इतिहास'), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 8),
                  if (_transactions.isEmpty)
                    Text(AirwayText.tr('No transactions yet.', 'अभी कोई लेन-देन नहीं हुआ है।')),
                  for (final t in _transactions) _TransactionTile(tx: t),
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
        Text(AirwayText.tr('Available balance', 'उपलब्ध बैलेंस'), style: TextStyle(color: Colors.white70, fontSize: 13)),
        const SizedBox(height: 6),
        Text('Rs ${balance.toStringAsFixed(2)}', style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w900)),
        const SizedBox(height: 12),
        Text('Pending: Rs ${pending.toStringAsFixed(2)}', style: const TextStyle(color: Colors.white70, fontSize: 12)),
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
    final sign = isCredit ? '+' : '-';
    final color = isCredit ? AirwayColors.success : AirwayColors.error;
    return Card(
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: color.withAlpha(20),
          child: Icon(isCredit ? Icons.arrow_downward : Icons.arrow_upward, color: color, size: 20),
        ),
        title: Text(tx.typeDisplay),
        subtitle: Text(tx.description),
        trailing: Text('$sign Rs ${tx.amount.toStringAsFixed(2)}', style: TextStyle(color: color, fontWeight: FontWeight.w700)),
      ),
    );
  }
}
