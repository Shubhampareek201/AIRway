import 'package:flutter/material.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/widgets/airway_motion.dart';
import 'package:airway/core/widgets/customer_ui.dart';
import 'package:airway/features/booking/presentation/booking_tracking_screen.dart';
import 'package:airway/features/booking/presentation/customer_order_screen.dart';
import 'package:airway/features/payment/data/customer_money.dart';
import 'package:airway/features/payment/data/payment_api.dart';
import 'package:airway/features/payment/data/payment_models.dart';

class PaymentResultScreen extends StatefulWidget {
  const PaymentResultScreen({
    super.key,
    required this.bookingId,
    this.paymentId,
    this.razorpayOrderId,
    this.razorpayPaymentId,
    this.razorpaySignature,
    this.paymentAmount,
    this.initialStatus,
    this.verificationResult,
    this.readStatus,
  });

  final int bookingId;
  final int? paymentId;
  final String? razorpayOrderId;
  final String? razorpayPaymentId;
  final String? razorpaySignature;
  final double? paymentAmount;
  final String? initialStatus;
  final Map<String, dynamic>? verificationResult;
  final Future<Map<String, dynamic>> Function(int booking, int? payment)?
  readStatus;

  @override
  State<PaymentResultScreen> createState() => _PaymentResultScreenState();
}

class _PaymentResultScreenState extends State<PaymentResultScreen> {
  Map<String, dynamic>? _receipt;
  bool _busy = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load(first: true);
  }

  Future<void> _load({bool first = false}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final selected =
          widget.paymentId ?? int.tryParse('${_receipt?['payment_id']}');
      final Map<String, dynamic> receipt;
      if (first && widget.verificationResult != null) {
        receipt = widget.verificationResult!;
      } else if (first &&
          widget.razorpayOrderId != null &&
          widget.razorpayPaymentId != null &&
          widget.razorpaySignature != null) {
        receipt = await PaymentApi.verifyPayment(
          razorpayOrderId: widget.razorpayOrderId!,
          razorpayPaymentId: widget.razorpayPaymentId!,
          razorpaySignature: widget.razorpaySignature!,
        );
      } else {
        // Pulling a receipt must never resubmit a gateway callback.
        receipt =
            await (widget.readStatus?.call(widget.bookingId, selected) ??
                PaymentApi.getPaymentStatus(
                  widget.bookingId,
                  paymentId: selected,
                ));
      }
      if ((receipt['booking_id'] != null &&
              receipt['booking_id'] != widget.bookingId) ||
          (selected != null && receipt['payment_id'] != selected) ||
          !const {
            'paid',
            'failed',
            'pending',
            'refunded',
            'multiple',
            'unpaid',
          }.contains(receipt['status'])) {
        throw const FormatException();
      }
      if (mounted) _receipt = receipt;
    } catch (_) {
      if (mounted) _failed = true;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _openBooking() {
    final order = int.tryParse('${_receipt?['airway_order_id']}');
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => order != null
            ? CustomerOrderScreen(orderId: order, openPayments: true)
            : BookingTrackingScreen(
                bookingId: widget.bookingId,
                serviceTitle: AirwayText.tr('Your service', 'आपकी सेवा'),
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final row = _receipt;
    final held = row != null && needsPaymentCheck(row);
    final status = _failed
        ? 'unknown'
        : held
        ? (row['check_state'] == 'review' ? 'review' : 'pending')
        : row?['status'];
    final paid = status == PaymentStatus.paid;
    final (title, message, icon, color) = switch (status) {
      'paid' => (
        t('Payment received', 'भुगतान मिल गया'),
        t(
          'Your payment is recorded. Check your booking for any remaining balance.',
          'भुगतान दर्ज हो गया। बाकी रकम बुकिंग में देखें।',
        ),
        Icons.check_circle_outline_rounded,
        CustomerUi.accent,
      ),
      'review' => (
        t('Payment under review', 'भुगतान की जाँच जारी है'),
        t(
          'Do not pay again. Contact AIRway support with your booking number.',
          'फिर से भुगतान न करें। बुकिंग नंबर के साथ सहायता टीम से संपर्क करें।',
        ),
        Icons.manage_search_rounded,
        CustomerUi.amber,
      ),
      'failed' => (
        t('Payment failed', 'भुगतान विफल'),
        t(
          'Check your order before trying again.',
          'फिर कोशिश करने से पहले ऑर्डर जाँचें।',
        ),
        Icons.error_outline_rounded,
        const Color(0xffac343a),
      ),
      'refunded' => (
        t('Refund recorded', 'रिफ़ंड दर्ज हुआ'),
        t(
          'Open your booking to track the refund.',
          'रिफ़ंड की जानकारी बुकिंग में देखें।',
        ),
        Icons.undo_rounded,
        CustomerUi.accent,
      ),
      'multiple' => (
        t('Order payments', 'ऑर्डर के भुगतान'),
        t(
          'Open your booking to see each payment separately.',
          'हर भुगतान की जानकारी बुकिंग में देखें।',
        ),
        Icons.receipt_long_outlined,
        CustomerUi.accent,
      ),
      'unpaid' => (
        t('No payment recorded', 'भुगतान दर्ज नहीं हुआ'),
        t(
          'Check your booking for the next step.',
          'आगे क्या करना है, बुकिंग में देखें।',
        ),
        Icons.receipt_outlined,
        CustomerUi.sub,
      ),
      'pending' => (
        t('Awaiting confirmation', 'पुष्टि बाकी है'),
        t(
          'If you were charged, do not pay again. Refresh to check the latest status.',
          'अगर पैसे कट गए हैं तो दोबारा भुगतान न करें। स्थिति रीफ़्रेश करें।',
        ),
        Icons.schedule_rounded,
        CustomerUi.amber,
      ),
      _ => (
        t('Unable to check payment', 'भुगतान की जाँच नहीं हो सकी'),
        t(
          'Check your connection and retry. If you were charged, do not pay again.',
          'इंटरनेट जाँचें और फिर कोशिश करें। पैसे कट गए हैं तो दोबारा भुगतान न करें।',
        ),
        Icons.cloud_off_rounded,
        CustomerUi.sub,
      ),
    };
    final amount = parsePaise(
      row?['amount'] ?? widget.paymentAmount?.toStringAsFixed(2),
    );
    final stage = switch (row?['payment_stage']) {
      'advance' => t('Booking advance', 'बुकिंग एडवांस'),
      'balance' => t('Service balance', 'बाकी भुगतान'),
      'extra_work' => t('Extra work', 'अतिरिक्त काम'),
      _ => t('Payment', 'भुगतान'),
    };
    final created = moneyDate(row?['booking_created_at']);
    final settled = moneyDate(row?['paid_at']);
    final reference =
        row?['razorpay_payment_id'] ??
        widget.razorpayPaymentId ??
        row?['payment_id'];
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: CustomerUi.bar(t('Payment status', 'भुगतान की स्थिति')),
      body: SafeArea(
        child: CustomerUi.frame(
          _busy && row == null
              ? const AirSkeleton()
              : ListView(
                  padding: const EdgeInsets.fromLTRB(18, 12, 18, 24),
                  children: [
                    AnimatedSwitcher(
                      duration: AirMotion.time(context),
                      child: Semantics(
                        key: ValueKey(status),
                        liveRegion: true,
                        child: Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 24,
                          ),
                          decoration: BoxDecoration(
                            color: color.withValues(alpha: .055),
                            borderRadius: BorderRadius.circular(22),
                          ),
                          child: Column(
                            children: [
                              if (paid)
                                const PaymentCheck()
                              else
                                CircleAvatar(
                                  radius: 29,
                                  backgroundColor: Colors.white,
                                  child: Icon(icon, color: color, size: 29),
                                ),
                              const SizedBox(height: 14),
                              Text(
                                title,
                                textAlign: TextAlign.center,
                                style: CustomerUi.page.copyWith(color: color),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                message,
                                textAlign: TextAlign.center,
                                style: CustomerUi.detail.copyWith(fontSize: 14),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 18),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        border: Border.all(color: CustomerUi.line),
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            '${t('Booking', 'बुकिंग')} #${widget.bookingId}',
                            style: CustomerUi.heading,
                          ),
                          if (!_failed && row != null) ...[
                            if (amount != null &&
                                status != 'multiple' &&
                                status != 'unpaid') ...[
                              const Divider(height: 24),
                              Text(stage, style: CustomerUi.detail),
                              Text(
                                '₹${decimalAmount(amount)}',
                                style: CustomerUi.page.copyWith(fontSize: 26),
                              ),
                            ],
                            if (reference != null)
                              _detail(
                                t('Payment reference', 'भुगतान संदर्भ'),
                                '$reference',
                              ),
                            if (widget.razorpayOrderId != null)
                              _detail(
                                t('Gateway order', 'पेमेंट ऑर्डर'),
                                widget.razorpayOrderId!,
                              ),
                            if (created.isNotEmpty)
                              _detail(
                                t('Booking created', 'बुकिंग का समय'),
                                created,
                              ),
                            if (settled.isNotEmpty)
                              _detail(t('Paid at', 'भुगतान का समय'), settled),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 22),
                    if (!paid && status != 'multiple') ...[
                      FilledButton.icon(
                        style: CustomerUi.primary,
                        onPressed: _busy ? null : () => _load(),
                        icon: _busy
                            ? const SizedBox.square(
                                dimension: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.refresh_rounded),
                        label: Text(
                          _busy
                              ? t('Checking…', 'जाँच जारी है…')
                              : t('Refresh status', 'स्थिति रीफ़्रेश करें'),
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                    OutlinedButton.icon(
                      onPressed: _openBooking,
                      icon: const Icon(Icons.receipt_long_outlined),
                      label: Text(t('View booking', 'बुकिंग देखें')),
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _detail(String label, String value) => Padding(
    padding: const EdgeInsets.only(top: 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: CustomerUi.detail),
        const SizedBox(height: 3),
        SelectableText(value, style: CustomerUi.title),
      ],
    ),
  );
}
