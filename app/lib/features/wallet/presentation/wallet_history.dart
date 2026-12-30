import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/core/widgets/customer_ui.dart';
import 'package:airway/features/payment/data/customer_money.dart';
import 'package:airway/features/wallet/data/wallet_models.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

/// Payment attempts and temporary holds are not completed wallet movements.
class WalletHistory extends StatelessWidget {
  const WalletHistory({super.key, required this.transactions});

  final List<WalletTransactionModel> transactions;

  @override
  Widget build(BuildContext context) {
    final entries = transactions
        .where(
          (tx) =>
              tx.status == 'completed' &&
              tx.amount.isFinite &&
              tx.amount > 0 &&
              const {'credit', 'debit', 'refund', 'cashback', 'promotional_credit'}.contains(tx.type),
        )
        .toList(growable: false);
    if (entries.isEmpty) {
      return SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 22),
          child: Text(
            AirwayText.tr('No wallet activity yet.', 'अभी कोई लेन-देन नहीं हुआ है।'),
            textAlign: TextAlign.center,
            style: CustomerUi.detail,
          ),
        ),
      );
    }

    return SliverList.builder(
      itemCount: entries.length,
      itemBuilder: (context, index) => _WalletRow(
        key: ValueKey(entries[index].id),
        entry: entries[index],
        divider: index < entries.length - 1,
      ),
    );
  }
}

class _WalletRow extends StatefulWidget {
  const _WalletRow({super.key, required this.entry, required this.divider});
  final WalletTransactionModel entry;
  final bool divider;

  @override
  State<_WalletRow> createState() => _WalletRowState();
}

class _WalletRowState extends State<_WalletRow> {
  static final _whole = NumberFormat.decimalPattern('en_IN')..maximumFractionDigits = 0;
  static final _fractional = NumberFormat.decimalPattern('en_IN')
    ..minimumFractionDigits = 2
    ..maximumFractionDigits = 2;
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final tx = widget.entry;
    final tr = AirwayText.tr;
    final used = tx.type == 'debit';
    final label = switch (tx.type) {
      'debit' => tr('Money used', 'पैसे इस्तेमाल हुए'),
      'refund' => tr('Refund received', 'रिफ़ंड मिला'),
      'cashback' => tr('Cashback received', 'कैशबैक मिला'),
      'promotional_credit' => tr('Reward added', 'रिवॉर्ड मिला'),
      _ => tr('Money added', 'पैसे जुड़े'),
    };
    final color = used ? AirwayColors.error : CustomerUi.accent;
    final number = (tx.amount % 1 == 0 ? _whole : _fractional).format(tx.amount);
    final date = moneyDate(tx.createdAt);
    return Semantics(
      expanded: date.isEmpty ? null : _expanded,
      hint: date.isEmpty
          ? null
          : _expanded
          ? tr('Hide date and time', 'तारीख और समय छिपाएँ')
          : tr('Show date and time', 'तारीख और समय देखें'),
      child: Material(
        color: Colors.white,
        child: InkWell(
          onTap: date.isEmpty ? null : () => setState(() => _expanded = !_expanded),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 13, horizontal: 2),
                child: Row(
                  children: [
                    CircleAvatar(
                      radius: 16,
                      backgroundColor: used ? AirwayColors.errorSoft : CustomerUi.wash,
                      child: Icon(
                        used ? Icons.north_east_rounded : Icons.south_west_rounded,
                        size: 17,
                        color: color,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: 10,
                            runSpacing: 4,
                            children: [
                              Text(label, style: CustomerUi.title),
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  '${used ? '−' : '+'}₹$number',
                                  style: CustomerUi.heading.copyWith(color: color),
                                ),
                              ),
                            ],
                          ),
                          AnimatedSize(
                            duration: CustomerUi.motion(context),
                            alignment: Alignment.topLeft,
                            child: _expanded
                                ? Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: Text(date, style: CustomerUi.detail),
                                  )
                                : const SizedBox.shrink(),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              if (widget.divider) const Divider(height: 1, indent: 46, color: CustomerUi.line),
            ],
          ),
        ),
      ),
    );
  }
}
