part of 'customer_home_screen.dart';

typedef _PastService = ({int id, String title});

/// One summary above the navigation bar, regardless of the number of visits.
/// Keep the appointment details and start codes behind an explicit tap.
class _BookingPopup extends StatelessWidget {
  const _BookingPopup({required this.booking, required this.count, required this.open});

  final Map<String, dynamic> booking;
  final int count;
  final VoidCallback open;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final hasOtp = booking['can_refresh'] == true;
    final status = switch (booking['status']) {
      'in_progress' => t('In progress', 'सेवा जारी है'),
      'assigned' => t('Assigned', 'प्रोफ़ेशनल तय हुआ'),
      'confirmed' => t('Confirmed', 'बुकिंग पक्की हुई'),
      _ => t('Pending', 'लंबित'),
    };
    final title = booking['service_title']?.toString().trim() ?? '';
    final when = DateTime.tryParse('${booking['scheduled_at']}')?.toLocal();
    final subtitle = [
      if (hasOtp) t('Service start OTP', 'सेवा शुरू करने का OTP') else status,
      if (when != null && !hasOtp) ...[
        DateUtils.isSameDay(when, DateTime.now())
            ? t('Today', 'आज') : MaterialLocalizations.of(context).formatMediumDate(when),
        TimeOfDay.fromDateTime(when).format(context),
      ],
    ].join(' · ');
    final opensSheet = hasOtp || count > 1;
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
                        hasOtp ? Icons.lock_outline_rounded : Icons.event_note_rounded,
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
    final code = _expires?.isAfter(DateTime.now()) == true ? data['code']?.toString() : null;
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
        if (data['can_refresh'] == true) ...[
          const Divider(height: 22, color: LocationLook.outline),
          if (code != null && code.isNotEmpty) ...[
            Text(t('Start OTP  $code', 'शुरुआत का OTP  $code'), style: const TextStyle(
              color: LocationLook.forest, fontWeight: FontWeight.w700, fontSize: 16,
            )),
            Text(t('Share only when the professional is ready to start.',
              'काम शुरू होने पर ही प्रोफ़ेशनल को कोड बताएँ।'),
              style: const TextStyle(color: LocationLook.muted, fontSize: 12)),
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
