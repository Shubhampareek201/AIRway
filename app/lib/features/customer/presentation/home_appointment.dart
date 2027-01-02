part of 'customer_home_screen.dart';

typedef _PastService = ({int id, String title});

/// One summary above the navigation bar, regardless of the number of visits.
/// The current code is visible here. Tap to see all visits and refresh options.
class _BookingPopup extends StatelessWidget {
  const _BookingPopup({required this.booking, required this.count, required this.open});

  final Map<String, dynamic> booking;
  final int count;
  final VoidCallback open;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final hasOtp = booking['can_refresh'] == true || booking['completion'] == true;
    if (hasOtp) return _VisitPass(data: booking, count: count, open: open);
    final status = switch (booking['status']) {
      'in_progress' => t('In progress', 'सेवा जारी है'),
      'assigned' => t('Assigned', 'प्रोफ़ेशनल तय हुआ'),
      'confirmed' => t('Confirmed', 'बुकिंग पक्की हुई'),
      _ => t('Pending', 'लंबित'),
    };
    final title = booking['service_title']?.toString().trim() ?? '';
    final when = DateTime.tryParse('${booking['scheduled_at']}')?.toLocal();
    final subtitle = [
      status,
      if (when != null) ...[
        DateUtils.isSameDay(when, DateTime.now())
            ? t('Today', 'आज') : MaterialLocalizations.of(context).formatMediumDate(when),
        TimeOfDay.fromDateTime(when).format(context),
      ],
    ].join(' · ');
    final opensSheet = count > 1;
    const radius = BorderRadius.all(Radius.circular(15));
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 480),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
        child: DecoratedBox(
          decoration: const BoxDecoration(
            borderRadius: radius,
            boxShadow: [
              BoxShadow(color: Color(0x15163E32), blurRadius: 12, offset: Offset(0, 2)),
            ],
          ),
          child: Material(
            color: Colors.white,
            shape: const RoundedRectangleBorder(
              side: BorderSide(color: _Ui.line), borderRadius: radius,
            ),
            child: InkWell(
              onTap: open,
              borderRadius: radius,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 52),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                  child: Row(children: [
                    CircleAvatar(
                      radius: 15, backgroundColor: _Ui.pale,
                      child: Icon(
                        Icons.event_note_rounded,
                        color: _Ui.green, size: 17,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title.isEmpty ? t('Your booking', 'आपकी बुकिंग') : title,
                          maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: _Ui.ink, fontSize: 13, fontWeight: FontWeight.w700, height: 1.25,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitle, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: _Ui.green, fontSize: 11.5, height: 1.25, fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    )),
                    const SizedBox(width: 6),
                    if (count > 1)
                      Text(
                        '+${count - 1}',
                        semanticsLabel: t('$count bookings', '$count बुकिंग'),
                        style: const TextStyle(color: _Ui.green, fontSize: 12, fontWeight: FontWeight.w700),
                      ),
                    Icon(
                      opensSheet ? Icons.keyboard_arrow_up_rounded : Icons.chevron_right_rounded,
                      size: 20, color: _Ui.green,
                      semanticLabel: opensSheet ? t('View bookings', 'बुकिंग देखें') : t('Track', 'स्थिति देखें'),
                    ),
                  ]),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String? _currentCode(Map<String, dynamic> data) {
  final code = data['code']?.toString() ?? '';
  final expiry = DateTime.tryParse('${data['expires_at']}');
  if (expiry?.isAfter(DateTime.now()) != true || !RegExp(r'^[0-9]{4}$').hasMatch(code)) return null;
  return code;
}

class _VisitPass extends StatefulWidget {
  const _VisitPass({required this.data, required this.count, required this.open});
  final Map<String, dynamic> data;
  final int count;
  final VoidCallback open;
  @override
  State<_VisitPass> createState() => _VisitPassState();
}

class _VisitPassState extends State<_VisitPass> {
  Timer? _expiry;

  void _schedule() {
    _expiry?.cancel();
    final time = DateTime.tryParse('${widget.data['expires_at']}');
    final left = time?.difference(DateTime.now());
    if (left != null && left > Duration.zero) {
      _expiry = Timer(left + const Duration(milliseconds: 10), () {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void initState() { super.initState(); _schedule(); }
  @override
  void didUpdateWidget(_VisitPass oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.data['expires_at'] != oldWidget.data['expires_at']) _schedule();
  }
  @override
  void dispose() { _expiry?.cancel(); super.dispose(); }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final data = widget.data;
    final finish = data['completion'] == true;
    final code = _currentCode(data);
    final purpose = finish ? t('Completion OTP', 'काम पूरा होने का OTP') : t('Start OTP', 'शुरुआत का OTP');
    final help = data['offline'] == true ? t('Reconnect to check your code', 'कोड देखने के लिए फिर कनेक्ट करें')
        : code == null ? finish ? t('Ask for a new code', 'नया कोड माँगें') : t('Tap to refresh', 'नए कोड के लिए टैप करें')
        : finish ? t('Share after checking the work', 'काम जाँचने के बाद ही बताएँ')
        : t('Share only when ready to start', 'काम शुरू करते समय ही बताएँ');
    final title = data['service_title']?.toString() ?? t('Your visit', 'आपकी सेवा');
    final digits = code == null ? const Icon(Icons.chevron_right_rounded, color: Colors.white) :
        Semantics(label: '$purpose ${code.split('').join(' ')}', excludeSemantics: true,
          child: Directionality(textDirection: TextDirection.ltr, child: Row(mainAxisSize: MainAxisSize.min, children: [
            for (final digit in code.split(''))
              Container(margin: const EdgeInsets.only(left: 3), alignment: Alignment.center,
                width: 25, height: 35,
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(7)),
                child: Text(digit, textScaler: TextScaler.noScaling, style: const TextStyle(
                  fontSize: 21, fontWeight: FontWeight.w800, color: _Ui.green))),
          ])));
    final label = Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(purpose, style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w800)),
      Text('#${data['booking_id']} · $title', maxLines: 2, overflow: TextOverflow.ellipsis,
        style: const TextStyle(color: Color(0xFFDBEFDE), fontSize: 12)),
    ]);
    return Container(
      constraints: const BoxConstraints(maxWidth: 520),
      margin: const EdgeInsets.fromLTRB(14, 5, 14, 8),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(18), boxShadow: const [
        BoxShadow(color: Color(0x362B8557), blurRadius: 16, offset: Offset(0, 4)),
      ]),
      child: Material(color: LocationLook.forest, borderRadius: BorderRadius.circular(18), clipBehavior: Clip.antiAlias,
        child: InkWell(onTap: widget.open, child: Padding(padding: const EdgeInsets.fromLTRB(14, 11, 14, 10),
          child: LayoutBuilder(builder: (context, box) {
            final stacked = box.maxWidth < 265 || MediaQuery.textScalerOf(context).scale(14) > 20;
            return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (stacked) ...[label, const SizedBox(height: 7), digits]
              else Row(children: [Expanded(child: label), const SizedBox(width: 6), digits]),
              const SizedBox(height: 6),
              Row(children: [
                const Icon(Icons.lock_outline_rounded, size: 13, color: Color(0xFFC9ECB9)),
                const SizedBox(width: 5),
                Expanded(child: Text(help, style: const TextStyle(color: Colors.white, fontSize: 11.5, height: 1.3))),
                if (widget.count > 1) Text(' +${widget.count - 1}', style: const TextStyle(color: Colors.white)),
                const Icon(Icons.keyboard_arrow_up_rounded, size: 16, color: Colors.white),
              ]),
            ]);
          }),
        )),
      ),
    );
  }
}

class _Appointment extends StatefulWidget {
  const _Appointment({
    super.key, required this.data, required this.open, required this.refresh,
  });

  final Map<String, dynamic> data;
  final VoidCallback open;
  final Future<void> Function() refresh;

  @override
  State<_Appointment> createState() => _AppointmentState();
}

class _AppointmentState extends State<_Appointment> {
  Timer? _expiry;
  bool _refreshing = false;
  bool _refreshFailed = false;

  DateTime? get _expires => DateTime.tryParse('${widget.data['expires_at']}');

  @override
  void initState() {
    super.initState();
    _scheduleExpiry();
  }

  @override
  void didUpdateWidget(_Appointment oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.data['expires_at'] != widget.data['expires_at']) _scheduleExpiry();
  }

  void _scheduleExpiry() {
    _expiry?.cancel();
    final remaining = _expires?.difference(DateTime.now());
    if (remaining == null || remaining <= Duration.zero) return;
    _expiry = Timer(remaining, () {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _expiry?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    setState(() {
      _refreshing = true;
      _refreshFailed = false;
    });
    try {
      await widget.refresh();
    } catch (_) {
      if (mounted) setState(() => _refreshFailed = true);
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final data = widget.data;
    final status = switch (data['status']) {
      'in_progress' => t('In progress', 'सेवा जारी है'),
      'assigned' => t('Professional assigned', 'प्रोफ़ेशनल तय हुआ'),
      'confirmed' => t('Confirmed', 'बुकिंग पक्की हुई'),
      _ => t('Booking pending', 'बुकिंग लंबित है'),
    };
    final when = DateTime.tryParse('${data['scheduled_at']}')?.toLocal();
    final worker = data['worker']?.toString().trim() ?? '';
    final local = MaterialLocalizations.of(context);
    final subtitle = [
      if (when != null) local.formatMediumDate(when),
      if (when != null) TimeOfDay.fromDateTime(when).format(context),
      if (worker.isNotEmpty) worker,
    ].join(' · ');
    final code = _currentCode(data);
    final finish = data['completion'] == true;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      decoration: BoxDecoration(
        color: _Ui.soft, borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _Ui.line),
      ),
      padding: const EdgeInsets.fromLTRB(12, 2, 10, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.calendar_today_rounded, size: 16, color: _Ui.green),
          const SizedBox(width: 8),
          Expanded(child: Text(status, style: const TextStyle(
            fontWeight: FontWeight.w600, fontSize: 12, color: _Ui.green,
          ))),
          TextButton(onPressed: widget.open, child: Text(t('Track', 'स्थिति देखें'))),
        ]),
        Text(data['service_title']?.toString() ?? t('Your service', 'आपकी सेवा'), style: const TextStyle(
          fontWeight: FontWeight.w700, fontSize: 14, color: _Ui.ink,
        )),
        if (subtitle.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(subtitle, style: const TextStyle(fontSize: 12, color: _Ui.sub)),
          ),
        if (data['can_refresh'] == true || finish) ...[
          const Divider(height: 22, color: LocationLook.outline),
          if (code != null && code.isNotEmpty) ...[
            Text(finish ? t('Completion OTP  $code', 'काम पूरा होने का OTP  $code')
                : t('Start OTP  $code', 'शुरुआत का OTP  $code'), style: const TextStyle(
              color: LocationLook.forest, fontWeight: FontWeight.w700, fontSize: 16,
            )),
            Text(finish ? t('Share only after checking the finished work.', 'काम पूरा होने पर जाँचकर ही कोड बताएँ।')
                : t('Share only when the professional is ready to start.',
              'काम शुरू होने पर ही प्रोफ़ेशनल को कोड बताएँ।'),
              style: const TextStyle(color: LocationLook.muted, fontSize: 12)),
          ] else if (data['offline'] == true) ...[
            Text(t('Reconnect to see the current code.', 'कोड के लिए इंटरनेट कनेक्शन जाँचें।')),
          ] else if (finish) ...[
            Text(t('Ask the professional to request another code.', 'प्रोफ़ेशनल से नया कोड माँगने को कहें।')),
          ] else ...[
            OutlinedButton(
              onPressed: _refreshing ? null : _refresh,
              child: Text(_refreshing
                  ? t('Refreshing…', 'अपडेट हो रहा है…')
                  : t('Refresh start OTP', 'नया स्टार्ट OTP लें')),
            ),
            if (_refreshFailed)
              Text(
                t('Could not refresh the OTP. Try again.', 'OTP अपडेट नहीं हुआ। फिर कोशिश करें।'),
                style: const TextStyle(color: AirwayColors.error, fontSize: 12),
              ),
          ],
        ],
      ]),
    );
  }
}
