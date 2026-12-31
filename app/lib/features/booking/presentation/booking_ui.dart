import 'package:airway/core/widgets/airway_motion.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/widgets/customer_ui.dart';
import 'package:airway/features/booking/data/booking_api.dart';

class BookingTag extends StatelessWidget {
  const BookingTag(this.label, {super.key, this.tone = CustomerUi.accent});
  final String label;
  final Color tone;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(color: tone.withValues(alpha: .09), borderRadius: BorderRadius.circular(10)),
    child: Padding(padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      child: Text(label, style: CustomerUi.action.copyWith(color: tone, fontSize: 11))),
  );
}

class BookingTabs extends StatelessWidget {
  const BookingTabs({super.key, required this.index, required this.onChange});
  final int index;
  final ValueChanged<int> onChange;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final labels = [t('Overview', 'सारांश'), t('Visit details', 'विज़िट'), t('Bill', 'बिल')];
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(color: CustomerUi.wash, borderRadius: BorderRadius.circular(16)),
      child: Stack(children: [
        Positioned.fill(child: AnimatedAlign(
          duration: CustomerUi.motion(context, 230), curve: Curves.easeOutCubic,
          alignment: AlignmentDirectional(index - 1.0, 0),
          child: FractionallySizedBox(widthFactor: 1 / labels.length, heightFactor: 1,
            child: DecoratedBox(decoration: BoxDecoration(
              color: Colors.white, borderRadius: BorderRadius.circular(12),
              boxShadow: const [BoxShadow(color: Color(0x17214735), blurRadius: 5, offset: Offset(0, 2))],
            )),
          ),
        )),
        Row(children: [
          for (var i = 0; i < labels.length; i++)
            Expanded(child: Semantics(button: true, selected: index == i,
              child: Material(type: MaterialType.transparency, child: InkWell(
                borderRadius: BorderRadius.circular(12), onTap: () => onChange(i),
                child: ConstrainedBox(constraints: const BoxConstraints(minHeight: 43),
                  child: Center(child: Padding(padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 3),
                    child: AnimatedDefaultTextStyle(
                      duration: CustomerUi.motion(context),
                      style: CustomerUi.title.copyWith(fontSize: 12.5, color: index == i ? CustomerUi.accent : CustomerUi.sub),
                      child: Text(labels[i], textAlign: TextAlign.center),
                    ),
                  )),
                ),
              )),
            )),
        ]),
      ]),
    );
  }
}

class BookingHeadline extends StatelessWidget {
  const BookingHeadline({super.key, required this.icon, required this.eyebrow,
      required this.title, required this.detail, this.progress, this.inactive = false, this.child, this.tone});
  final Color? tone;
  final IconData icon;
  final String eyebrow, title, detail;
  final double? progress;
  final bool inactive;
  final Widget? child;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
    duration: CustomerUi.motion(context, 250),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(20),
      boxShadow: inactive ? const [] : [
        BoxShadow(color: (tone ?? CustomerUi.accent).withValues(alpha: .15),
            blurRadius: 16, offset: const Offset(0, 5)),
      ],
      gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
        colors: inactive ? const [Color(0xFF354441), Color(0xFF52615D)]
            : tone == null ? const [Color(0xFF193D31), Color(0xFF33634D)]
            : [Color.lerp(tone, Colors.black, .31)!, tone!]),
    ),
    padding: const EdgeInsets.all(17),
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        if (icon == Icons.person_search_outlined) const MatchingIcon()
        else Icon(icon, color: Colors.white, size: 19),
        const SizedBox(width: 8),
        Expanded(child: Text(eyebrow, style: CustomerUi.detail.copyWith(
            color: Colors.white, fontWeight: FontWeight.w600))),
      ]),
      const SizedBox(height: 12),
      AnimatedSwitcher(
        duration: CustomerUi.motion(context),
        layoutBuilder: (current, previous) => Stack(alignment: Alignment.centerLeft,
            children: [...previous, if (current != null) current]),
        child: Text(title, key: ValueKey(title), style: CustomerUi.page.copyWith(color: Colors.white)),
      ),
      if (detail.isNotEmpty) ...[
        const SizedBox(height: 6),
        Text(detail, style: CustomerUi.detail.copyWith(color: Colors.white)),
      ],
      if (progress != null) ...[
        const SizedBox(height: 15),
        TweenAnimationBuilder<double>(
          tween: Tween<double>(begin: 0, end: progress!.clamp(0, 1).toDouble()),
          duration: CustomerUi.motion(context, 350), curve: Curves.easeOutCubic,
          builder: (_, value, _) => LinearProgressIndicator(
            value: value, minHeight: 5, borderRadius: BorderRadius.circular(6),
            color: const Color(0xFFC9E8BC), backgroundColor: Colors.white24,
          ),
        ),
      ],
      if (child != null) ...[const SizedBox(height: 12), child!],
    ]),
  );
}

/// Only the authenticated order detail supplies codes. One start code covers
/// an appointment, while each service has its own completion code.
class BookingCode extends StatefulWidget {
  const BookingCode({super.key, required this.data, required this.subject, required this.start,
      required this.reload, this.issueStart});
  final Map<String, dynamic> data;
  final String subject;
  final bool start;
  final Future<void> Function() reload;
  final Future<void> Function()? issueStart;

  @override
  State<BookingCode> createState() => _BookingCodeState();
}

class _BookingCodeState extends State<BookingCode> with WidgetsBindingObserver {
  Timer? _expiry;
  bool _visible = false;
  bool _busy = false;
  String? _error;

  DateTime? get _until => DateTime.tryParse('${widget.data['expires_at']}')?.toLocal();
  String? get _code {
    final code = widget.data['code']?.toString() ?? '';
    if (widget.data['expired'] == true || _until?.isAfter(DateTime.now()) != true ||
        !RegExp(r'^[0-9]{4}$').hasMatch(code)) return null;
    return code;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _schedule();
  }

  @override
  void didUpdateWidget(BookingCode oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.data['code'] != widget.data['code'] || oldWidget.data['expires_at'] != widget.data['expires_at']) {
      _visible = false;
      _error = null;
      _schedule();
    }
  }

  void _schedule() {
    _expiry?.cancel();
    final left = _until?.difference(DateTime.now());
    if (left == null || left <= Duration.zero) return;
    _expiry = Timer(left + const Duration(milliseconds: 10), () {
      if (mounted) setState(() => _visible = false);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (mounted && state != AppLifecycleState.resumed && _visible) setState(() => _visible = false);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _expiry?.cancel();
    super.dispose();
  }

  Future<void> _request() async {
    if (_busy) return;
    setState(() { _busy = true; _error = null; });
    try {
      if (widget.start && widget.issueStart != null) await widget.issueStart!();
      if (mounted) await widget.reload();
    } catch (_) {
      if (mounted) setState(() => _error = AirwayText.tr(
          'Could not refresh the code. Wait a moment and try again.',
          'कोड अपडेट नहीं हुआ। थोड़ा रुककर फिर कोशिश करें।'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final code = _code;
    final start = widget.start;
    return Padding(padding: const EdgeInsets.only(top: 10), child: CustomerPanel(
      color: CustomerUi.wash,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Icon(Icons.lock_outline_rounded, size: 18, color: CustomerUi.accent),
          const SizedBox(width: 7),
          Expanded(child: Text(start ? t('Start OTP', 'काम शुरू करने का OTP')
              : t('Completion OTP', 'काम पूरा होने का OTP'), style: CustomerUi.title)),
        ]),
        const SizedBox(height: 5),
        Text(widget.subject, style: CustomerUi.title),
        const SizedBox(height: 4),
        Text(start
            ? t('Share only after your professional arrives and you are ready to start.',
                'प्रोफ़ेशनल के पहुँचने और काम शुरू करने के लिए तैयार होने पर ही बताएँ।')
            : t('Check the finished work before sharing this code.',
                'यह कोड बताने से पहले पूरा हुआ काम जाँच लें।'), style: CustomerUi.detail),
        if (code == null && !start)
          Text(t('Code expired. Ask the professional for a new one.',
              'कोड की अवधि खत्म हुई। प्रोफ़ेशनल से नया कोड माँगें।'), style: CustomerUi.detail),
        if (_error != null) Text(_error!, style: CustomerUi.detail.copyWith(color: CustomerUi.amber)),
        const SizedBox(height: 8),
        if (code == null)
          OutlinedButton(
            onPressed: _busy ? null : _request,
            child: Text(_busy ? t('Checking…', 'जाँच जारी है…') : start && widget.issueStart != null
                ? t('Get start OTP', 'शुरुआती OTP लें') : t('Refresh status', 'स्थिति अपडेट करें')),
          )
        else
          Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8, children: [
              Text(_visible ? code : '•' * code.length,
                  style: CustomerUi.page.copyWith(fontSize: 21, color: CustomerUi.accent, letterSpacing: 3)),
              TextButton.icon(
                onPressed: () => setState(() => _visible = !_visible && _code != null),
                icon: Icon(_visible ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 18),
                label: Text(_visible ? t('Hide', 'छिपाएँ') : t('Show code', 'कोड देखें')),
              ),
              if (_visible && !start)
                IconButton(tooltip: t('Copy code', 'कोड कॉपी करें'), icon: const Icon(Icons.copy_rounded, size: 19),
                  onPressed: () async {
                    final current = _code;
                    if (current == null) return;
                    await Clipboard.setData(ClipboardData(text: current));
                    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(t('Code copied', 'कोड कॉपी हो गया'))));
                  }),
            ]),
        if (code != null && _until != null)
          Text(t('Valid until ${TimeOfDay.fromDateTime(_until!).format(context)}',
              '${TimeOfDay.fromDateTime(_until!).format(context)} तक मान्य'), style: CustomerUi.detail),
      ]),
    ));
  }
}

class BookingPhoto extends StatefulWidget {
  const BookingPhoto(this.url, {super.key});
  final String url;
  @override
  State<BookingPhoto> createState() => _BookingPhotoState();
}

class _BookingPhotoState extends State<BookingPhoto> {
  late Future<Map<String, String>> _headers = BookingApi.getAuthHeaders();

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    Widget retry() => TextButton.icon(
      onPressed: () => setState(() => _headers = BookingApi.getAuthHeaders()),
      icon: const Icon(Icons.refresh_rounded), label: Text(t('Reload photo', 'फ़ोटो दोबारा लोड करें')),
    );
    return FutureBuilder<Map<String, String>>(
      future: _headers,
      builder: (context, snapshot) {
        if (snapshot.hasError) return retry();
        if (!snapshot.hasData) return const LinearProgressIndicator();
        final provider = NetworkImage(widget.url, headers: snapshot.data);
        return Semantics(button: true, label: t('Open photo', 'फ़ोटो खोलें'), child: InkWell(
          onTap: () => showDialog<void>(context: context, builder: (d) => Dialog.fullscreen(
            backgroundColor: Colors.black,
            child: SafeArea(child: Stack(fit: StackFit.expand, children: [
              InteractiveViewer(maxScale: 5, child: Image(image: provider, fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => const Center(child: Icon(Icons.broken_image_outlined, color: Colors.white)))),
              Positioned(top: 8, right: 8, child: IconButton.filled(
                tooltip: t('Close', 'बंद करें'), onPressed: () => Navigator.pop(d), icon: const Icon(Icons.close_rounded))),
            ])),
          )),
          child: ClipRRect(borderRadius: BorderRadius.circular(12), child: SizedBox(
            width: double.infinity, height: 148,
            child: Stack(fit: StackFit.expand, children: [
              Image(image: provider, fit: BoxFit.cover, errorBuilder: (_, _, _) => Center(child: retry())),
              const Positioned(bottom: 8, right: 8, child: CircleAvatar(radius: 15, backgroundColor: Colors.black54,
                  child: Icon(Icons.zoom_in, size: 18, color: Colors.white))),
            ]),
          )),
        ));
      },
    );
  }
}
