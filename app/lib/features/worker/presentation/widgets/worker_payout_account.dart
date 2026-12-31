import 'package:flutter/foundation.dart' show kReleaseMode;
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/features/worker/data/worker_api.dart';
import 'package:airway/features/worker/data/worker_models.dart';
import 'package:airway/features/worker/presentation/worker_ui.dart';

// Used only for reward requests created before bank confirmation was introduced.
String maskedWorkerUpi(String value) {
  final id = value.trim();
  if (id.isEmpty) return '—';
  final at = id.indexOf('@');
  if (at <= 0 || at != id.lastIndexOf('@')) return '••••';
  final tail = at > 3 ? id.substring(at - 2, at) : '';
  return '••••$tail${id.substring(at)}';
}

class WorkerPayoutAccount extends StatelessWidget {
  const WorkerPayoutAccount({
    super.key, required this.bank, required this.onApply,
    this.draft = false, this.enabled = true, this.hint,
  });

  final WorkerBank? bank;
  final Future<void> Function(WorkerBank) onApply;
  final bool draft, enabled;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    // Never collect a real account number through the sample-only editor.
    if (kReleaseMode) {
      return ListTile(
        leading: const WorkerIcon(Icons.account_balance_outlined, size: 42),
        title: Text(t('Payout bank account', 'भुगतान का बैंक खाता')),
        subtitle: Text(t('Bank verification is unavailable. Contact support.',
            'बैंक सत्यापन अभी उपलब्ध नहीं है। सहायता से संपर्क करें।')),
      );
    }
    final saved = bank;
    return Card(
      color: Colors.white, margin: EdgeInsets.zero, shape: WorkerLook.outline,
      elevation: 0, clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: !enabled ? null : () => showModalBottomSheet<void>(
          context: context, isScrollControlled: true, useSafeArea: true,
          backgroundColor: Colors.white, constraints: const BoxConstraints(maxWidth: 560),
          shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
          builder: (_) => _BankEditor(current: saved, draft: draft, onApply: onApply),
        ),
        child: Padding(padding: const EdgeInsets.all(15), child: Row(children: [
          const WorkerIcon(Icons.account_balance_outlined, size: 42),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(t('Payout bank account', 'भुगतान का बैंक खाता'), style: WorkerLook.heading),
            const SizedBox(height: 4),
            AnimatedSwitcher(duration: WorkerLook.motion(context), child: Text(
              saved?.masked ?? t('Add a bank account', 'बैंक खाता जोड़ें'),
              key: ValueKey(saved?.masked),
              style: WorkerLook.title.copyWith(color: WorkerLook.green),
            )),
            if (saved != null) Text(saved.holder, style: WorkerLook.small),
            if (hint != null || saved == null) Text(hint ?? (draft
                ? t('You can add it later.', 'आप इसे बाद में जोड़ सकते हैं।')
                : t('Required for earnings and rewards.', 'कमाई और रिवॉर्ड निकालने के लिए ज़रूरी है।')),
                style: WorkerLook.small),
          ])),
          Icon(saved == null ? Icons.add_circle_outline : Icons.edit_outlined, size: 20, color: WorkerLook.green),
        ])),
      ),
    );
  }
}

class _BankEditor extends StatefulWidget {
  const _BankEditor({required this.current, required this.draft, required this.onApply});
  final WorkerBank? current;
  final bool draft;
  final Future<void> Function(WorkerBank) onApply;

  @override
  State<_BankEditor> createState() => _BankEditorState();
}

class _BankEditorState extends State<_BankEditor> {
  final _account = TextEditingController();
  final _repeat = TextEditingController();
  final _ifsc = TextEditingController();
  Timer? _timer;
  int _revision = 0;
  bool _checking = false, _saving = false, _visible = false;
  String? _error;
  WorkerBank? _preview;

  String get _code => _ifsc.text.trim().toUpperCase();
  bool get _match => _account.text == _repeat.text;
  bool get _ready => _match && _account.text.length >= 9 &&
      RegExp(r'^[A-Z]{4}0[A-Z0-9]{6}$').hasMatch(_code);

  @override
  void dispose() {
    _timer?.cancel();
    _account.dispose();
    _repeat.dispose();
    _ifsc.dispose();
    super.dispose();
  }

  void _changed() {
    _timer?.cancel();
    _revision++;
    setState(() {
      _checking = false;
      _preview = null;
      _error = null;
    });
    if (_ready) _timer = Timer(const Duration(milliseconds: 500), _verify);
  }

  void _sample(String number) {
    _account.text = number;
    _repeat.text = number;
    _ifsc.text = 'DEMO0000001';
    FocusScope.of(context).unfocus();
    _changed();
  }

  Future<void> _verify() async {
    _timer?.cancel();
    if (!_ready || _checking || _saving) return;
    final t = AirwayText.tr;
    // Local builds only send synthetic test details, even if a real account
    // number is entered accidentally.
    if (_code != 'DEMO0000001' || !const {'000000002411', '000000007302'}.contains(_account.text)) {
      setState(() => _error = t('Choose one of the two sample accounts. Real banks are disabled.',
          'दिए गए डेमो खातों में से एक चुनें। असली बैंक अभी उपलब्ध नहीं हैं।'));
      return;
    }
    final revision = _revision;
    setState(() { _checking = true; _error = null; });
    try {
      final result = await WorkerApi.verifyBank(_account.text, _repeat.text, _code);
      if (!mounted || revision != _revision) return;
      setState(() => _preview = result);
      FocusScope.of(context).unfocus();
    } catch (error) {
      if (!mounted || revision != _revision) return;
      setState(() => _error = switch (error is BankRequestError ? error.status : null) {
        400 || 422 => t('Check the account number and IFSC.', 'खाता संख्या और IFSC जाँचें।'),
        429 => t('Too many attempts. Try again in a minute.', 'एक मिनट बाद फिर कोशिश करें।'),
        503 => t('Bank verification is disabled on this server.', 'इस सर्वर पर बैंक जाँच बंद है।'),
        _ => t('Could not check the bank. Retry when connected.', 'बैंक जाँच नहीं हुई। कनेक्शन देखकर फिर कोशिश करें।'),
      });
    } finally {
      if (mounted && revision == _revision) setState(() => _checking = false);
    }
  }

  Future<void> _save() async {
    final verified = _preview;
    if (verified == null || _saving || _checking) return;
    setState(() => _saving = true);
    try {
      await widget.onApply(verified);
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _preview = null;
        _error = AirwayText.tr('Could not confirm the change. Verify again or refresh your profile.',
            'बदलाव की पुष्टि नहीं हुई। फिर जाँचें या प्रोफ़ाइल रीफ़्रेश करें।');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final preview = _preview;
    final mismatch = _repeat.text.isNotEmpty && !_match;
    final showMismatch = mismatch && (_repeat.text.length >= _account.text.length || _code.isNotEmpty);
    final invalidCode = _code.length == 11 && !RegExp(r'^[A-Z]{4}0[A-Z0-9]{6}$').hasMatch(_code);
    Widget field(TextEditingController ctrl, String label, {String? error, bool code = false}) =>
        TextField(
          controller: ctrl, enabled: !_saving,
          autocorrect: false, enableSuggestions: false, enableIMEPersonalizedLearning: false,
          textDirection: TextDirection.ltr,
          obscureText: ctrl == _account && !_visible,
          textCapitalization: code ? TextCapitalization.characters : TextCapitalization.none,
          keyboardType: code ? TextInputType.text : TextInputType.number,
          textInputAction: code ? TextInputAction.done : TextInputAction.next,
          inputFormatters: [
            if (!code) FilteringTextInputFormatter.digitsOnly,
            if (code) FilteringTextInputFormatter.allow(RegExp('[a-zA-Z0-9]')),
            LengthLimitingTextInputFormatter(code ? 11 : 18),
          ],
          onChanged: (_) => _changed(),
          decoration: InputDecoration(
            labelText: label, errorText: error, errorMaxLines: 2,
            border: const OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(13))),
            suffixIcon: ctrl != _account ? null : IconButton(
              tooltip: _visible ? t('Hide account number', 'खाता संख्या छिपाएँ') : t('Show account number', 'खाता संख्या दिखाएँ'),
              onPressed: () => setState(() => _visible = !_visible),
              icon: Icon(_visible ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 20),
            ),
          ),
        );

    return SafeArea(top: false, child: SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(20, 14, 20, MediaQuery.viewInsetsOf(context).bottom + 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const WorkerIcon(Icons.account_balance_outlined, size: 40),
          const SizedBox(width: 10),
          Expanded(child: Text(widget.current == null ? t('Add bank account', 'बैंक खाता जोड़ें')
              : t('Change bank account', 'बैंक खाता बदलें'), style: WorkerLook.page)),
          IconButton(onPressed: _saving ? null : () => Navigator.pop(context),
              tooltip: t('Close', 'बंद करें'), icon: const Icon(Icons.close_rounded)),
        ]),
        const SizedBox(height: 12),
        Text(t('Demo only. Choose a sample account. Do not enter real bank details.',
          'सिर्फ़ डेमो के लिए। सैंपल खाता चुनें। असली बैंक की जानकारी न डालें।'),
          style: WorkerLook.title.copyWith(color: WorkerLook.amber)),
        const SizedBox(height: 5),
        Wrap(spacing: 8, children: [
          for (final number in const ['000000002411', '000000007302'])
            ActionChip(label: Text('•••• ${number.substring(8)}'),
              onPressed: _saving ? null : () => _sample(number)),
        ]),
        const SizedBox(height: 14),
        field(_account, t('Account number', 'खाता संख्या'),
          error: _account.text.isNotEmpty && _account.text.length < 9 && _repeat.text.isNotEmpty
            ? t('Enter at least 9 digits.', 'कम से कम 9 अंक डालें।') : null),
        const SizedBox(height: 14),
        field(_repeat, t('Confirm account number', 'खाता संख्या दोबारा डालें'),
          error: showMismatch ? t('Account numbers do not match.', 'दोनों खाता संख्याएँ मेल नहीं खातीं।') : null),
        const SizedBox(height: 14),
        field(_ifsc, 'IFSC', code: true,
          error: invalidCode ? t('Check the 11-character IFSC.', '11 अक्षर का IFSC जाँचें।') : null),
        const SizedBox(height: 14),
        AnimatedSize(duration: WorkerLook.motion(context), child: Semantics(liveRegion: true,
          child: preview != null ? _BankSummary(preview)
              : _checking ? const LinearProgressIndicator()
              : Text(_error ?? t('The account holder’s name will appear after verification.',
                  'जाँच के बाद खाताधारक का नाम दिखेगा।'),
                  style: WorkerLook.small.copyWith(color: _error == null ? WorkerLook.muted : AirwayColors.error)),
        )),
        if (widget.current != null) ...[
          const SizedBox(height: 10),
          Text(t('Replaces ${widget.current!.masked} for future requests only.',
              'सिर्फ़ आगे के अनुरोधों के लिए ${widget.current!.masked} की जगह लेगा।'), style: WorkerLook.small),
        ],
        const SizedBox(height: 16),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: WorkerLook.green, minimumSize: const Size(48, 50)),
          onPressed: _saving || _checking ? null : preview != null ? _save : _ready ? _verify : null,
          child: Text(_saving ? t('Saving…', 'सेव हो रहा है…')
              : _checking ? t('Checking…', 'जाँच जारी है…')
              : preview == null ? t('Verify account', 'खाता जाँचें')
              : widget.draft ? t('Use this account', 'यह खाता चुनें') : t('Confirm & save', 'पुष्टि करके सेव करें')),
        ),
      ]),
    ));
  }
}

class _BankSummary extends StatelessWidget {
  const _BankSummary(this.bank);
  final WorkerBank bank;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity, padding: const EdgeInsets.all(14),
    decoration: const BoxDecoration(color: WorkerLook.soft, borderRadius: WorkerLook.corners),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(bank.demo ? AirwayText.tr('Demo account holder', 'डेमो खाताधारक')
          : AirwayText.tr('Account holder', 'खाताधारक'), style: WorkerLook.small),
      const SizedBox(height: 4),
      Text(bank.holder, style: WorkerLook.heading),
      Text(bank.masked, style: WorkerLook.title),
      Text(bank.ifsc, style: WorkerLook.small),
    ]),
  );
}

Future<bool> reviewBankPayout(BuildContext context, WorkerBank bank, String amount, {bool rewards = false}) async {
  final t = AirwayText.tr;
  return await showModalBottomSheet<bool>(
    context: context, isScrollControlled: true, useSafeArea: true, backgroundColor: Colors.white,
    constraints: const BoxConstraints(maxWidth: 560),
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (sheet) => SafeArea(top: false, child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(rewards ? t('Review reward payout', 'रिवॉर्ड भुगतान की जाँच') : t('Review payout', 'भुगतान की जाँच'), style: WorkerLook.page),
        const SizedBox(height: 8),
        Text(amount, style: WorkerLook.page.copyWith(fontSize: 28, color: WorkerLook.green)),
        const SizedBox(height: 14),
        _BankSummary(bank),
        const SizedBox(height: 12),
        if (!bank.demo) Text(rewards
            ? t('The requested reward balance will go to AIRway for review.', 'रिवॉर्ड निकासी अनुरोध AIRway को समीक्षा के लिए जाएगा।')
            : t('The full balance will be reserved until AIRway reviews your request. Another payout requires an unlock.',
                'समीक्षा तक पूरी रकम अलग रखी जाएगी। अगले भुगतान के लिए निकासी फिर खुलनी चाहिए।'),
            style: WorkerLook.small),
        if (bank.demo) Text(t('Demo only. No money will be transferred.', 'सिर्फ़ डेमो। असली पैसे ट्रांसफ़र नहीं होंगे।'),
            style: WorkerLook.title.copyWith(color: WorkerLook.amber)),
        const SizedBox(height: 18),
        FilledButton(onPressed: () => Navigator.pop(sheet, true), child: Text(bank.demo
            ? t('Transfer $amount · Demo', '$amount ट्रांसफ़र करें · डेमो')
            : t('Request $amount', '$amount का अनुरोध करें'))),
        TextButton(onPressed: () => Navigator.pop(sheet, false), child: Text(t('Go back', 'वापस जाएँ'))),
      ]),
    )),
  ) ?? false;
}
