import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/features/worker/data/worker_api.dart';
import 'package:airway/features/worker/presentation/worker_ui.dart';

class WorkerStartOtp extends StatefulWidget {
  const WorkerStartOtp({
    super.key, required this.assignmentId, required this.adminReviewPending,
    required this.onChanged,
  });

  final int assignmentId;
  final bool adminReviewPending;
  final Future<void> Function() onChanged;

  @override
  State<WorkerStartOtp> createState() => _WorkerStartOtpState();
}

class _WorkerStartOtpState extends State<WorkerStartOtp> {
  final _controller = TextEditingController();
  bool _busy = false;
  bool _requested = false;
  String? _error;

  @override
  void didUpdateWidget(covariant WorkerStartOtp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.adminReviewPending && !widget.adminReviewPending) {
      _requested = false;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _verify(String code) async {
    if (_busy || code.length != 4) return;
    final t = AirwayText.tr;
    final refresh = widget.onChanged;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await WorkerApi.startJob(widget.assignmentId, startOtp: code);
    } catch (error) {
      if (!mounted) return;
      _controller.clear();
      final message = error.toString().toLowerCase();
      final limited = ['too many', '429', 'expired', 'refresh'].any(message.contains);
      setState(() {
        _busy = false;
        _error = limited
            ? t('Ask the customer to refresh the OTP or request admin verification.',
                'ग्राहक से नया OTP माँगें या एडमिन से जाँच का अनुरोध करें।')
            : t('Could not verify. Check the code and try again.',
                'पुष्टि नहीं हुई। कोड जाँचकर फिर कोशिश करें।');
      });
      return;
    }
    if (mounted) {
      _controller.clear();
      FocusScope.of(context).unfocus();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(t('OTP verified. Service started.', 'OTP सही है। काम शुरू हो गया।')),
      ));
    }
    await refresh();
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _requestReview() async {
    if (_busy || widget.adminReviewPending || _requested) return;
    final t = AirwayText.tr;
    var message = '';
    final reason = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(builder: (context, update) => AlertDialog(
        scrollable: true,
        title: Text(t('Request OTP verification', 'OTP जाँच का अनुरोध')),
        content: TextField(
          minLines: 3, maxLines: 5, maxLength: 1000,
          onChanged: (value) => update(() => message = value.trim()),
          decoration: InputDecoration(
            labelText: t('What went wrong?', 'क्या समस्या हुई?'),
            helperText: t('Use at least 20 characters. Work can start after admin approval.',
                'कम से कम 20 अक्षर लिखें। एडमिन की मंज़ूरी के बाद काम शुरू होगा।'),
            helperMaxLines: 5,
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: Text(t('Cancel', 'रद्द करें'))),
          FilledButton(
            onPressed: message.length < 20 ? null : () => Navigator.pop(dialogContext, message),
            child: Text(t('Send request', 'अनुरोध भेजें')),
          ),
        ],
      )),
    );
    if (reason == null || !mounted || _busy || widget.adminReviewPending) return;
    final refresh = widget.onChanged;
    setState(() => _busy = true);
    try {
      await WorkerApi.requestStartOtpException(widget.assignmentId, reason: reason);
    } catch (error) {
      if (mounted) {
        setState(() => _busy = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(t('Could not send request: $error', 'अनुरोध नहीं भेज सके: $error')),
        ));
      }
      return;
    }
    if (mounted) setState(() => _requested = true);
    await refresh();
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      TextField(
        controller: _controller, enabled: !_busy,
        style: WorkerLook.page.copyWith(letterSpacing: 6),
        keyboardType: TextInputType.number, maxLength: 4,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        decoration: InputDecoration(
          prefixIcon: const Icon(Icons.lock_outline_rounded), counterText: '',
          labelText: t('Customer’s 4-digit OTP', 'ग्राहक का 4 अंकों का OTP'),
          helperText: t('The service starts when the code is verified.', 'OTP की पुष्टि पर काम शुरू होगा।'),
          helperMaxLines: 3, errorMaxLines: 5, errorText: _error,
        ),
        onChanged: (value) {
          setState(() => _error = null);
          if (value.length == 4) _verify(value);
        },
      ),
      const SizedBox(height: 10),
      if (_busy)
        const LinearProgressIndicator(minHeight: 5)
      else
        WorkerProgress(_controller.text.length / 4, label: t('Start OTP', 'शुरुआती OTP')),
      if (!_busy && (widget.adminReviewPending || _requested))
        Padding(padding: const EdgeInsets.only(top: 10),
          child: WorkerTag(t('Admin review pending', 'एडमिन समीक्षा बाकी है'), color: WorkerLook.amber))
      else if (!_busy)
        Align(alignment: Alignment.centerRight, child: TextButton(
          onPressed: _requestReview, child: Text(t('OTP issue? Request verification', 'OTP की समस्या? जाँच का अनुरोध करें')),
        )),
    ]);
  }
}
