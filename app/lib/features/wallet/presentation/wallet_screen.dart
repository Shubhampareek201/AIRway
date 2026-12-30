import 'package:flutter/material.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/features/wallet/data/wallet_api.dart';
import 'package:airway/features/wallet/data/wallet_models.dart';
import 'package:airway/features/payment/data/customer_money.dart';
import 'package:razorpay_flutter/razorpay_flutter.dart';
import 'package:airway/features/wallet/wallet_policy.dart';
import 'package:airway/core/widgets/customer_ui.dart';
import 'package:airway/features/wallet/presentation/wallet_history.dart';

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
        setState(() {
          _loading = false;
          _loadFailed = true;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AirwayText.tr('Could not load wallet.', 'वॉलेट लोड नहीं हो सका।'))),
        );
      }
    }
  }

  Future<void> _showTopUpDialog() async {
    if (_busy) return;
    final tr = AirwayText.tr;
    final unfinished = _transactions
        .where(
          (tx) =>
              tx.type == 'credit' &&
              tx.status == 'pending' &&
              tx.referenceId.startsWith('order_') &&
              tx.amount.isFinite &&
              tx.amount > 0,
        )
        .toList(growable: false);
    int? resumeId;
    int? selected;
    var typed = '';
    final confirmed = await showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) {
          final value = selected ?? parsePaise(typed);
          final amountPaise = value ?? 0;
          final valid = amountPaise > 0 && amountPaise <= 999999999999;
          return AlertDialog(
            scrollable: true,
            title: Text(
              resumeId == null
                  ? tr('Add money', 'पैसे जोड़ें')
                  : tr('Resume top-up', 'पैसे जोड़ना जारी रखें'),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (resumeId == null) ...[
                  Wrap(
                    spacing: 6,
                    children: [
                      for (final amount in [100, 200, 500, 1000])
                        ChoiceChip(
                          label: Text('₹$amount'),
                          selected: selected == amount * 100,
                          onSelected: (enabled) => update(() {
                            selected = enabled ? amount * 100 : null;
                            typed = '';
                          }),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    key: ValueKey(selected),
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    enabled: selected == null,
                    onChanged: (text) => update(() => typed = text),
                    decoration: InputDecoration(
                      labelText: selected == null ? 'Custom amount' : 'Deselect amount to edit',
                      prefixText: '₹ ',
                      border: const OutlineInputBorder(),
                      errorText: typed.isNotEmpty && !valid
                          ? 'Enter a positive amount with up to 2 decimals.'
                          : null,
                      errorMaxLines: 2,
                    ),
                  ),
                  if (unfinished.isNotEmpty)
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      shape: const Border(),
                      collapsedShape: const Border(),
                      title: Text(
                        tr('Resume an earlier top-up', 'पहले का भुगतान जारी रखें'),
                        style: CustomerUi.title,
                      ),
                      children: [
                        for (final tx in unfinished)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text('₹${tx.amount.toStringAsFixed(2)}', style: CustomerUi.title),
                            subtitle: Text(moneyDate(tx.createdAt), style: CustomerUi.detail),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: () => update(() {
                              resumeId = tx.id;
                              selected = paise(tx.amount.toStringAsFixed(2));
                            }),
                          ),
                      ],
                    ),
                ] else
                  Text(
                    tr(
                      'Already charged? Refresh your wallet and wait for confirmation. Continue only if you haven’t paid.',
                      'पैसे कट गए हैं तो वॉलेट रीफ़्रेश करें और पुष्टि का इंतज़ार करें। भुगतान नहीं किया है तभी आगे बढ़ें।',
                    ),
                  ),
                const SizedBox(height: 12),
                Text(WalletPolicy.use, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                const SizedBox(height: 5),
                Text(WalletPolicy.noCash, style: const TextStyle(fontSize: 12, height: 1.4)),
                const SizedBox(height: 5),
                Text(
                  AirwayText.tr(
                    'Credits appear after payment verification.',
                    'भुगतान की पुष्टि के बाद पैसे जुड़ेंगे।',
                  ),
                  style: const TextStyle(fontSize: 12, color: AirwayColors.textSecondary),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(AirwayText.tr('Cancel', 'रद्द करें')),
              ),
              FilledButton(
                onPressed: valid ? () => Navigator.pop(ctx, value) : null,
                child: Text(
                  valid
                      ? tr(
                          'Continue · ₹${decimalAmount(amountPaise)}',
                          'आगे बढ़ें · ₹${decimalAmount(amountPaise)}',
                        )
                      : tr('Continue', 'आगे बढ़ें'),
                ),
              ),
            ],
          );
        },
      ),
    );
    if (confirmed == null || !mounted || _busy) return;
    setState(() => _busy = true);
    try {
      final data = await WalletApi.startTopUp(amount: decimalAmount(confirmed), resumeId: resumeId);
      if (!mounted) return;
      final id = data['id'];
      final order = data['order_id']?.toString() ?? '';
      final key = data['key_id']?.toString() ?? '';
      if (id is! int ||
          order.isEmpty ||
          key.isEmpty ||
          data['currency'] != 'INR' ||
          data['amount_paise'] != confirmed ||
          (resumeId != null && resumeId != id)) {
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
          final entry = await WalletApi.confirmTopUp(
            transactionId: id,
            razorpayPaymentId: paymentId,
            razorpayOrderId: order,
            razorpaySignature: signature,
          );
          if (entry.status != 'completed') throw const FormatException('Awaiting confirmation');
          final amount = decimalAmount(confirmed);
          _finishTopUp(tr('₹$amount added to your wallet.', 'वॉलेट में ₹$amount जुड़ गए।'));
        } catch (_) {
          _finishTopUp(
            tr(
              'If charged, refresh your wallet before paying again.',
              'पैसे कट गए हैं तो दोबारा भुगतान करने से पहले वॉलेट रीफ़्रेश करें।',
            ),
          );
        }
      });
      gateway.on(Razorpay.EVENT_PAYMENT_ERROR, (PaymentFailureResponse _) {
        if (_gateway == gateway && !_confirming) {
          _finishTopUp(
            tr(
              'Payment unconfirmed. If charged, refresh first. Otherwise, resume from Add money.',
              'भुगतान की पुष्टि नहीं हुई। पैसे कटे हैं तो पहले रीफ़्रेश करें। नहीं कटे हैं तो “पैसे जोड़ें” से फिर शुरू करें।',
            ),
          );
        }
      });
      gateway.on(Razorpay.EVENT_EXTERNAL_WALLET, (ExternalWalletResponse _) {
        if (_gateway == gateway && !_confirming) {
          _finishTopUp(
            tr('Refresh your wallet to check the payment.', 'भुगतान देखने के लिए वॉलेट रीफ़्रेश करें।'),
          );
        }
      });
      gateway.open({
        'key': key,
        'order_id': order,
        'amount': confirmed,
        'currency': 'INR',
        'name': 'AIRway',
        'description': 'Wallet top-up',
        'theme': {'color': '#075B43'},
      });
    } catch (_) {
      _finishTopUp(
        tr(
          'Could not open payment. Refresh your wallet before trying again.',
          'भुगतान नहीं खुला। फिर कोशिश करने से पहले वॉलेट रीफ़्रेश करें।',
        ),
      );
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
      backgroundColor: Colors.white,
      appBar: CustomerUi.bar(AirwayText.tr('AIRway Wallet', 'AIRway वॉलेट')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _loadFailed
          ? Center(
              child: TextButton(
                onPressed: _load,
                child: Text(AirwayText.tr('Refresh wallet', 'वॉलेट रीफ़्रेश करें')),
              ),
            )
          : CustomerUi.frame(
              RefreshIndicator(
                onRefresh: _load,
                child: CustomScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    SliverToBoxAdapter(child: _walletHeader()),
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                      sliver: WalletHistory(transactions: _transactions),
                    ),
                  ],
                ),
              ),
            ),
    );
  }

  Widget _walletHeader() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _BalanceCard(balance: _wallet?.balance ?? 0, pending: _wallet?.pendingBalance ?? 0),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AirwayColors.primarySoft,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.info_outline_rounded, color: AirwayColors.primary, size: 18),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      WalletPolicy.use,
                      style: const TextStyle(
                        color: AirwayColors.primary,
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                        height: 1.35,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      WalletPolicy.noCash,
                      style: const TextStyle(color: AirwayColors.textSecondary, fontSize: 12, height: 1.45),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: _busy ? null : _showTopUpDialog,
          style: CustomerUi.primary,
          icon: const Icon(Icons.add_rounded, size: 20),
          label: Text(AirwayText.tr('Add money', 'पैसे जोड़ें')),
        ),
        const SizedBox(height: 24),
        Text(AirwayText.tr('History', 'लेन-देन'), style: CustomerUi.heading),
      ],
    ),
  );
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
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            AirwayText.tr('Available for final balances', 'अंतिम भुगतान के लिए उपलब्ध'),
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
          const SizedBox(height: 6),
          Text(
            '₹${balance.toStringAsFixed(2)}',
            style: const TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.w800),
          ),
          if (pending > 0) ...[
            const SizedBox(height: 12),
            Text(
              AirwayText.tr(
                'On hold · ₹${pending.toStringAsFixed(2)}',
                'होल्ड पर · ₹${pending.toStringAsFixed(2)}',
              ),
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
          ],
        ],
      ),
    );
  }
}
