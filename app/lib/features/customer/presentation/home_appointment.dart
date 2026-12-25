part of 'customer_home_screen.dart';

typedef _PastService = ({int id, String title});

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
    setState(() => _refreshing = true);
    try {
      await widget.refresh();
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
        color: const Color(0xFFF1F7F2), borderRadius: BorderRadius.circular(18),
        border: Border.all(color: LocationLook.outline),
      ),
      padding: const EdgeInsets.fromLTRB(15, 10, 12, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.calendar_today_rounded, size: 16, color: _Ui.green),
          const SizedBox(width: 8),
          Expanded(child: Text(status, style: const TextStyle(
            fontWeight: FontWeight.w700, fontSize: 13, color: _Ui.green,
          ))),
          TextButton(onPressed: widget.open, child: Text(t('Track', 'स्थिति देखें'))),
        ]),
        Text(data['service_title'].toString(), style: const TextStyle(
          fontWeight: FontWeight.w800, fontSize: 17, color: LocationLook.forest,
        )),
        if (subtitle.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(subtitle, style: const TextStyle(fontSize: 13, color: LocationLook.muted)),
          ),
        if (data['can_refresh'] == true) ...[
          const Divider(height: 22, color: LocationLook.outline),
          if (code != null && code.isNotEmpty) ...[
            Text(t('Start OTP  $code', 'शुरुआत का OTP  $code'), style: const TextStyle(
              color: LocationLook.forest, fontWeight: FontWeight.w900, fontSize: 19,
            )),
            Text(t('Share only when the professional is ready to start.',
              'काम शुरू होने पर ही प्रोफ़ेशनल को कोड बताएँ।'),
              style: const TextStyle(color: LocationLook.muted, fontSize: 12)),
          ] else
            OutlinedButton(
              onPressed: _refreshing ? null : _refresh,
              child: Text(t('Refresh start OTP', 'नया स्टार्ट OTP लें')),
            ),
        ],
      ]),
    );
  }
}
