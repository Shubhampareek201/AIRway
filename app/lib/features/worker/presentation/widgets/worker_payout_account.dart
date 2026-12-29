import 'package:flutter/material.dart';

import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/features/worker/presentation/worker_ui.dart';

String maskedWorkerUpi(String value) {
  final id = value.trim();
  if (id.isEmpty) return '—';
  final at = id.indexOf('@');
  if (at <= 0 || at != id.lastIndexOf('@')) return '••••';
  final tail = at > 3 ? id.substring(at - 2, at) : '';
  return '••••$tail${id.substring(at)}';
}

class _UpiMark extends StatelessWidget {
  const _UpiMark();

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Container(
      width: 46, height: 48, alignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        gradient: const LinearGradient(
          begin: Alignment.topLeft, end: Alignment.bottomRight,
          colors: [WorkerLook.green, WorkerLook.forest],
        ),
      ),
      child: const Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.account_balance_rounded, color: Colors.white, size: 20),
        SizedBox(height: 3),
        Text('UPI', textScaler: TextScaler.noScaling,
            style: TextStyle(color: Color(0xFFDAECCD), fontSize: 10, height: 1, letterSpacing: 1.4, fontWeight: FontWeight.w800)),
      ]),
    ),
  );
}

/// Profile and application forms stage the ID until the parent form is saved.
/// From Earnings, the sheet waits for the profile PATCH before closing.
class WorkerPayoutAccount extends StatelessWidget {
  const WorkerPayoutAccount({
    super.key, required this.upi, required this.onApply,
    this.draft = false, this.enabled = true, this.hint,
  });

  final String upi;
  final Future<void> Function(String) onApply;
  final bool draft;
  final bool enabled;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final hasId = upi.trim().isNotEmpty;
    final compact = MediaQuery.sizeOf(context).width < 340 ||
        MediaQuery.textScalerOf(context).scale(12) > 16;
    final action = hasId ? t('Edit', 'बदलें') : t('Add', 'जोड़ें');
    return Material(
      color: Colors.white,
      shape: WorkerLook.outline,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: !enabled ? null : () => showModalBottomSheet<void>(
          context: context, isScrollControlled: true, useSafeArea: true,
          enableDrag: false, backgroundColor: Colors.white,
          constraints: const BoxConstraints(maxWidth: 560),
          shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
          builder: (_) => _UpiEditor(initial: upi.trim(), onApply: onApply, draft: draft),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 15),
          child: Row(children: [
            const _UpiMark(),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(t('Payout account', 'भुगतान खाता'), style: WorkerLook.title),
              const SizedBox(height: 3),
              AnimatedSwitcher(
                duration: WorkerLook.motion(context),
                child: Text(hasId ? maskedWorkerUpi(upi)
                    : draft ? t('UPI ID • Optional', 'UPI ID • वैकल्पिक')
                    : t('Add your UPI ID', 'अपनी UPI ID जोड़ें'),
                    key: ValueKey(upi), style: WorkerLook.small, textDirection: hasId ? TextDirection.ltr : null),
              ),
              if (hint != null) Text(hint!, style: WorkerLook.small.copyWith(color: WorkerLook.amber)),
            ])),
            const SizedBox(width: 8),
            if (compact)
              Icon(hasId ? Icons.edit_outlined : Icons.add_rounded, color: WorkerLook.green, semanticLabel: action)
            else
              WorkerTag(action, icon: hasId ? Icons.edit_outlined : Icons.add_rounded),
          ]),
        ),
      ),
    );
  }
}

class _UpiEditor extends StatefulWidget {
  const _UpiEditor({required this.initial, required this.onApply, required this.draft});
  final String initial;
  final Future<void> Function(String) onApply;
  final bool draft;

  @override
  State<_UpiEditor> createState() => _UpiEditorState();
}

class _UpiEditorState extends State<_UpiEditor> {
  late final _controller = TextEditingController(text: widget.initial);
  final _focus = FocusNode();
  bool _review = false;
  bool _remove = false;
  bool _busy = false;
  bool _touched = false;
  bool _failed = false;

  String get _value => _controller.text.trim();
  // Format feedback only. No bank lookup or ownership verification takes place.
  bool get _valid => _value.length <= 100 &&
      RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._+-]*@[a-zA-Z0-9][a-zA-Z0-9.-]*$').hasMatch(_value);

  @override
  void dispose() {
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _preview({bool remove = false}) {
    if (_busy || _review) return;
    if (!remove && (!_valid || _value == widget.initial)) {
      setState(() => _touched = true);
      return;
    }
    _focus.unfocus();
    setState(() {
      _review = true;
      _remove = remove;
      _failed = false;
    });
  }

  void _edit() {
    setState(() {
      _review = false;
      _remove = false;
      _failed = false;
    });
    _focus.requestFocus();
  }

  Future<void> _save() async {
    if (_busy || !_review) return;
    setState(() { _busy = true; _failed = false; });
    try {
      await widget.onApply(_remove ? '' : _value);
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (mounted) setState(() { _busy = false; _failed = true; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final existing = widget.initial.isNotEmpty;
    final invalid = _touched && !_valid;
    final heading = _remove ? t('Remove UPI ID?', 'UPI ID हटाएँ?')
        : _review ? t('Check your UPI ID', 'अपनी UPI ID जाँचें')
        : existing ? t('Edit payout account', 'भुगतान खाता बदलें')
        : t('Add payout account', 'भुगतान खाता जोड़ें');
    final action = _remove ? t('Remove UPI ID', 'UPI ID हटाएँ')
        : !_review ? t('Review UPI ID', 'UPI ID जाँचें')
        : widget.draft ? t('Use this ID', 'यह ID चुनें') : t('Save UPI ID', 'UPI ID सहेजें');
    return PopScope(
      canPop: !_busy && !_review,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_busy && _review) _edit();
      },
      child: SafeArea(top: false, child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 16, 20, MediaQuery.viewInsetsOf(context).bottom + 16),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            const _UpiMark(),
            const SizedBox(width: 12),
            Expanded(child: Text(heading, style: WorkerLook.page)),
            IconButton(
              onPressed: _busy ? null : () => Navigator.pop(context),
              tooltip: t('Close', 'बंद करें'), icon: const Icon(Icons.close_rounded),
            ),
          ]),
          const SizedBox(height: 16),
          AnimatedSize(
            alignment: Alignment.topCenter, duration: WorkerLook.motion(context, 220),
            curve: Curves.easeOutCubic,
            child: _review ? Container(
              width: double.infinity, padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(color: _remove ? AirwayColors.errorSoft : WorkerLook.soft,
                  borderRadius: WorkerLook.corners),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(_remove ? t('Current UPI ID', 'मौजूदा UPI ID') : t('UPI ID for payouts', 'भुगतान की UPI ID'),
                    style: WorkerLook.small),
                const SizedBox(height: 5),
                Text(_remove ? widget.initial : _value, textDirection: TextDirection.ltr, style: WorkerLook.page),
                if (existing && !_remove) ...[
                  const SizedBox(height: 8),
                  Text(t('Replaces ${maskedWorkerUpi(widget.initial)}', 'पुरानी ID · ${maskedWorkerUpi(widget.initial)}'),
                      style: WorkerLook.small),
                ],
              ]),
            ) : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(t('Use the UPI ID shown in your payments app.',
                  'अपने पेमेंट ऐप में दिख रही UPI ID डालें।'), style: WorkerLook.small),
              const SizedBox(height: 16),
              TextField(
                controller: _controller, focusNode: _focus, autofocus: !existing,
                keyboardType: TextInputType.emailAddress, textInputAction: TextInputAction.done,
                autocorrect: false, enableSuggestions: false, textDirection: TextDirection.ltr,
                style: WorkerLook.heading,
                onChanged: (input) => setState(() {
                  _touched = input.length > 100 || input.trim().contains(RegExp(r'\s')) ||
                      input.indexOf('@') != input.lastIndexOf('@');
                }),
                onTapOutside: (_) {
                  _focus.unfocus();
                  if (_value.isNotEmpty) setState(() => _touched = true);
                },
                onSubmitted: (_) => _preview(),
                decoration: InputDecoration(
                  labelText: 'UPI ID', hintText: 'name@bank', floatingLabelBehavior: FloatingLabelBehavior.always,
                  helperText: invalid ? null : t('Example · name@bank', 'उदाहरण · name@bank'),
                  helperMaxLines: 2,
                  prefixIcon: const Icon(Icons.alternate_email_rounded, color: WorkerLook.green),
                  suffixIcon: _controller.text.isEmpty ? null : IconButton(
                    tooltip: t('Clear', 'खाली करें'), icon: const Icon(Icons.cancel_outlined, size: 19),
                    onPressed: () {
                      _controller.clear();
                      setState(() => _touched = false);
                      _focus.requestFocus();
                    },
                  ),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                  errorMaxLines: 3,
                  errorText: !invalid ? null : _value.length > 100
                      ? t('Use up to 100 characters.', 'अधिकतम 100 अक्षर डालें।')
                      : t('Enter a UPI ID like name@bank, without spaces.', 'बिना स्पेस के name@bank जैसी UPI ID डालें।'),
                ),
              ),
            ]),
          ),
          const SizedBox(height: 14),
          WorkerInfo(_review ? Icons.info_outline_rounded : Icons.lock_outline_rounded,
            !_review ? t('Never enter your PIN or OTP here.', 'यहाँ अपना PIN या OTP कभी न डालें।')
                : _remove ? t('Future requests will have no UPI ID. Existing requests stay unchanged.',
                    'आगे के अनुरोधों में UPI ID नहीं होगी। पुराने अनुरोध नहीं बदलेंगे।')
                : t('Check the spelling. This ID will apply to new requests only.',
                    'ID ध्यान से जाँचें। यह सिर्फ़ नए अनुरोधों पर लागू होगी।')),
          if (_failed) Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(t('Could not confirm the update. Check your connection and try again.',
                'बदलाव की पुष्टि नहीं हुई। कनेक्शन जाँचकर दोबारा कोशिश करें।'),
                style: WorkerLook.small.copyWith(color: AirwayColors.error)),
          ),
          const SizedBox(height: 18),
          FilledButton.icon(
            onPressed: _busy ? null : _review ? _save
                : (_value.isEmpty || _value == widget.initial) ? null : () => _preview(),
            style: FilledButton.styleFrom(
              minimumSize: const Size(48, 50), backgroundColor: _remove ? AirwayColors.error : WorkerLook.green,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            icon: _busy ? const SizedBox.square(dimension: 17, child: CircularProgressIndicator(strokeWidth: 2))
                : Icon(_remove ? Icons.delete_outline_rounded : _review ? Icons.check_rounded : Icons.arrow_forward_rounded, size: 19),
            label: Text(_busy ? t('Saving…', 'सहेज रहे हैं…') : action),
          ),
          if (_review)
            TextButton(onPressed: _busy ? null : _edit, child: Text(t('Back to edit', 'वापस जाकर बदलें')))
          else if (existing)
            TextButton(onPressed: () => _preview(remove: true),
                child: Text(t('Remove UPI ID', 'UPI ID हटाएँ'), style: const TextStyle(color: AirwayColors.error))),
        ]),
      )),
    );
  }
}
