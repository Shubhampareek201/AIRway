import 'package:airway/core/widgets/customer_ui.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:airway/features/booking/data/booking_api.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/features/payment/data/customer_money.dart';
import 'booking_ui.dart';

class BookingTrackingScreen extends StatefulWidget {
  final int bookingId;
  final String serviceTitle;
  final String initialStatus;

  const BookingTrackingScreen({
    super.key,
    required this.bookingId,
    required this.serviceTitle,
    this.initialStatus = 'pending',
  });

  @override
  State<BookingTrackingScreen> createState() => _BookingTrackingScreenState();
}

class _BookingTrackingScreenState extends State<BookingTrackingScreen> with WidgetsBindingObserver {
  static const _green = CustomerUi.accent;
  static const _ink = CustomerUi.ink;
  static const _muted = CustomerUi.sub;
  static const _line = CustomerUi.line;

  Timer? _poller;
  Map<String, dynamic> _tracking = {};
  String _status = 'pending';
  bool _loading = true;
  bool _refreshing = false;
  String? _error;

  bool get _terminal => _status == 'completed' ||
      _status == 'cancelled' || _status == 'expired' || _status == 'visit_review' || _status == 'disputed';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _status = widget.initialStatus;
    _refresh();
    _poller = Timer.periodic(const Duration(seconds: 20), (_) {
      if (mounted && !_terminal && ModalRoute.of(context)?.isCurrent == true &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        _refresh(silent: true);
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (mounted && state == AppLifecycleState.resumed && !_terminal) _refresh(silent: true);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poller?.cancel();
    super.dispose();
  }

  Future<void> _openWorkerContact({required bool message}) async {
    final phone = _tracking['worker_phone']?.toString();
    if (_tracking['worker_contact_available'] != true || phone == null || phone.isEmpty) return;
    final uri = Uri(scheme: message ? 'sms' : 'tel', path: phone);
    var opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      // The device may have no dialler or SMS handler.
    }
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Could not open the phone app.', 'फोन ऐप नहीं खुल सका।'))),
      );
    }
  }

  Future<void> _refresh({bool silent = false}) async {
    if (_refreshing) return;
    _refreshing = true;
    if (!silent && mounted && _tracking.isEmpty) setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await BookingApi.trackBooking(widget.bookingId);
      if (!mounted) return;
      setState(() {
        _tracking = result;
        _status = result['service_expired'] == true ? 'expired'
            : result['visit_overdue'] == true ? 'visit_review' : result['status']?.toString() ?? _status;
        _loading = false;
        _error = null;
      });
      if (_terminal) _poller?.cancel();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = AirwayText.tr('Check your connection to see the latest status.',
            'ताज़ा स्थिति के लिए कनेक्शन जाँचें।');
      });
    } finally {
      _refreshing = false;
    }
  }

  String get _statusText {
    switch (_status) {
      case 'pending': return AirwayText.tr('Finding a professional', 'प्रोफ़ेशनल खोज रहे हैं');
      case 'confirmed': return AirwayText.tr('Booking confirmed', 'बुकिंग कन्फ़र्म हो गई');
      case 'assigned': return AirwayText.tr('Professional assigned', 'प्रोफ़ेशनल असाइन हो गया');
      case 'in_progress': return AirwayText.tr('Service in progress', 'सेवा जारी है');
      case 'completed': return AirwayText.tr('Service completed', 'सेवा पूरी हो गई');
      case 'expired': return AirwayText.tr('Appointment expired', 'विज़िट का समय निकल गया');
      case 'visit_review': return AirwayText.tr('Under review', 'समीक्षा जारी है');
      case 'cancelled': return AirwayText.tr('Booking cancelled', 'बुकिंग रद्द हो गई');
      case 'disputed': return AirwayText.tr('Booking under review', 'बुकिंग की समीक्षा हो रही है');
      default: return _status.replaceAll('_', ' ');
    }
  }

  @override
  Widget build(BuildContext context) {
    final assigned = _tracking['is_assigned'] == true;
    final workerLatitude = double.tryParse(_tracking['worker_latitude']?.toString() ?? '');
    final workerLongitude = double.tryParse(_tracking['worker_longitude']?.toString() ?? '');
    final location = !_terminal && assigned && _error == null &&
        _tracking['location_is_fresh'] == true &&
        workerLatitude != null && workerLatitude.abs() <= 90 &&
        workerLongitude != null && workerLongitude.abs() <= 180
        ? LatLng(workerLatitude, workerLongitude) : null;
    final rawRoute = _tracking['route_coordinates'] as List? ?? const [];
    final routePoints = rawRoute
        .whereType<List>()
        .where((point) => point.length >= 2)
        .map((point) => LatLng(
              double.tryParse(point[0].toString()) ?? double.nan,
              double.tryParse(point[1].toString()) ?? double.nan,
            ))
        .where((p) => p.latitude.abs() <= 90 && p.longitude.abs() <= 180)
        .toList(growable: false);
    final routeEtaSeconds = int.tryParse(_tracking['route_eta_seconds']?.toString() ?? '');
    final routeEtaMinutes = routeEtaSeconds == null || routeEtaSeconds < 0
        ? null
        : (routeEtaSeconds / 60).ceil();
    final started = _status == 'in_progress' || _status == 'completed';
    final completed = _status == 'completed';
    final cancelled = _status == 'cancelled';
    final t = AirwayText.tr;
    final arrived = _tracking['arrived_at'] != null;
    final stopped = cancelled || _status == 'disputed' || _status == 'expired' || _status == 'visit_review';
    final milestones = <(String, bool, dynamic)>[
      (t('Booking placed', 'बुकिंग की गई'), true, _tracking['created_at']),
      (t('Professional assigned', 'प्रोफ़ेशनल मिला'), assigned || started || arrived, _tracking['accepted_at']),
      if (arrived || !started)
        (t('Professional arrived', 'प्रोफ़ेशनल पहुँचे'), arrived, _tracking['arrived_at']),
      (t('Service started', 'सेवा शुरू हुई'), started || _tracking['started_at'] != null, _tracking['started_at']),
      (t('Service completed', 'सेवा पूरी हुई'), completed || _tracking['completed_at'] != null, _tracking['completed_at']),
    ];
    final next = milestones.indexWhere((step) => !step.$2);
    final title = arrived && _status == 'assigned' ? t('Professional arrived', 'प्रोफ़ेशनल पहुँच गए हैं') : _statusText;
    final detail = _status == 'expired'
        ? t('No professional confirmed in time. No cancellation fee applies.',
            'तय समय तक पुष्टि नहीं हुई। रद्द करने का शुल्क नहीं लगेगा।')
        : _status == 'visit_review' ? t('AIRway is reviewing this appointment.', 'AIRway इस विज़िट की जाँच कर रहा है।')
        : _terminal ? '' : started
        ? t('Check the work before sharing your completion OTP.', 'काम जाँचने के बाद ही अंतिम OTP बताएँ।')
        : arrived ? t('Open the order overview for your start OTP.', 'शुरुआती OTP के लिए ऑर्डर का सारांश खोलें।')
        : assigned ? t('Share your start OTP only after arrival.', 'प्रोफ़ेशनल के आने के बाद ही शुरुआती OTP बताएँ।')
        : t('Professional details will appear here after assignment.', 'प्रोफ़ेशनल मिलने पर जानकारी यहाँ दिखेगी।');
    return Scaffold(
      backgroundColor: CustomerUi.soft,
      appBar: CustomerUi.bar(t('Track service', 'सेवा ट्रैक करें'), actions: [
        IconButton(icon: const Icon(Icons.refresh_rounded), tooltip: t('Refresh', 'रीफ़्रेश करें'),
          onPressed: _loading ? null : () => _refresh()),
      ]),
      body: SafeArea(top: false, child: CustomerUi.frame(
        _loading ? const Center(child: CircularProgressIndicator(color: _green))
        : RefreshIndicator(onRefresh: _refresh, color: _green,
          child: ListView(physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 24), children: [
              if (_error != null)
                CustomerMessage(icon: Icons.cloud_off_outlined,
                  title: _tracking.isEmpty ? t('Tracking unavailable', 'स्थिति नहीं मिली')
                      : t('Showing last known status', 'पिछली जानकारी दिखाई गई है'),
                  detail: _error!, action: t('Retry', 'फिर कोशिश करें'), onPressed: () => _refresh()),
              if (_tracking.isNotEmpty) ...[
                BookingHeadline(icon: Icons.route_outlined, inactive: stopped || _error != null,
                  eyebrow: '${widget.serviceTitle} · #${widget.bookingId}',
                  title: title, detail: _error == null ? detail : ''),
                const SizedBox(height: 12),
              if (location != null)
                Container(
                  height: 212 + MediaQuery.textScalerOf(context).scale(42),
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: _line),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                        child: Row(
                          children: [
                            const Icon(Icons.my_location_rounded, color: _green, size: 18),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                AirwayText.tr('Professional live location', 'प्रोफ़ेशनल की लाइव लोकेशन'),
                                style: const TextStyle(fontWeight: FontWeight.w800, color: _ink),
                              ),
                            ),
                            if (routeEtaMinutes != null && routePoints.length >= 2)
                              Text(
                                '~$routeEtaMinutes min',
                                style: const TextStyle(color: _green, fontSize: 11, fontWeight: FontWeight.w900),
                              ),

                          ],
                        ),
                      ),
                      Expanded(
                        child: FlutterMap(
                          options: MapOptions(
                            initialCenter: location,
                            initialZoom: 15,
                            interactionOptions: const InteractionOptions(
                              flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
                            ),
                          ),
                          children: [
                            TileLayer(
                              urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                              userAgentPackageName: 'com.airwayservices.airway',
                            ),
                            if (routePoints.length >= 2)
                              PolylineLayer(
                                polylines: [
                                  Polyline(
                                    points: routePoints,
                                    strokeWidth: 4,
                                    color: _green,
                                  ),
                                ],
                              ),
                            MarkerLayer(
                              markers: [
                                Marker(
                                  point: location,
                                  width: 46,
                                  height: 46,
                                  child: const Icon(Icons.location_on_rounded, color: _green, size: 42),
                                ),
                                if (routePoints.length >= 2)
                                  Marker(
                                    point: routePoints.last,
                                    width: 38,
                                    height: 38,
                                    child: const Icon(
                                      Icons.home_rounded,
                                      color: Color(0xFFB7791F),
                                      size: 30,
                                    ),
                                  ),
                              ],
                            ),
                            RichAttributionWidget(
                              attributions: [
                                TextSourceAttribution('© OpenStreetMap contributors'),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                if (location == null && assigned && !_terminal && _error == null && !arrived && !started)
                  Padding(padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 6),
                    child: Text(_tracking['location_unavailable_reason']?.toString().trim().isNotEmpty == true
                        ? _tracking['location_unavailable_reason'].toString()
                        : t('Live location unavailable. Status updates will continue.',
                            'लाइव लोकेशन उपलब्ध नहीं है। स्थिति अपडेट होती रहेगी।'), style: CustomerUi.detail)),
                if (assigned && !_terminal) const SizedBox(height: 10),
              if (assigned)
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(18), border: Border.all(color: _line)),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(AirwayText.tr('Your professional', 'आपके प्रोफ़ेशनल'), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900, color: _ink)),
                    const SizedBox(height: 12),
                    if (_tracking['worker_unavailable'] == true)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Text(
                          AirwayText.tr('This professional is temporarily unavailable. AIRway operations is reviewing your booking.', 'यह प्रोफ़ेशनल अभी उपलब्ध नहीं है। AIRway टीम आपकी बुकिंग की समीक्षा कर रही है।'),
                          style: TextStyle(color: _muted, fontSize: 12, height: 1.4),
                        ),
                      ),
                    Row(children: [
                      CircleAvatar(
                        radius: 28,
                        backgroundColor: const Color(0xFFEAF1EA),
                        backgroundImage: (_tracking['worker_photo']?.toString().isNotEmpty ?? false)
                            ? NetworkImage(_tracking['worker_photo'].toString())
                            : null,
                        child: (_tracking['worker_photo']?.toString().isNotEmpty ?? false)
                            ? null
                            : const Icon(Icons.person_rounded, color: _green),
                      ),
                      const SizedBox(width: 12),
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(_tracking['worker_name']?.toString() ?? AirwayText.tr('Assigned professional', 'असाइन किया गया प्रोफ़ेशनल'),
                            style: const TextStyle(fontWeight: FontWeight.w800, color: _ink)),
                        if (_tracking['worker_unavailable'] != true)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.verified_rounded, color: _green, size: 14),
                                const SizedBox(width: 4),
                                Flexible(child: Text(
                                  AirwayText.tr('AIRway verified professional', 'AIRway वेरिफ़ाइड प्रोफ़ेशनल'),
                                  style: const TextStyle(
                                    color: _green,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                  ),
                                )),
                              ],
                            ),
                          ),
                        if (_tracking['worker_rating'] != null)
                          Text(AirwayText.tr('★ ${_tracking['worker_rating']} (${_tracking['worker_rating_count'] ?? 0} ratings)', '★ ${_tracking['worker_rating']} (${_tracking['worker_rating_count'] ?? 0} रेटिंग)'),
                              style: const TextStyle(color: _muted, fontSize: 12)),
                        if ((_tracking['worker_experience_years'] ?? 0) > 0)
                          Text(AirwayText.tr('${_tracking['worker_experience_years']} years experience', '${_tracking['worker_experience_years']} साल का अनुभव'),
                              style: const TextStyle(color: _muted, fontSize: 12)),
                      ])),
                    ]),
                    if (_error == null && _tracking['worker_contact_available'] == true && (_tracking['worker_phone']?.toString().isNotEmpty ?? false))
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Wrap(spacing: 10, children: [
                          OutlinedButton.icon(
                            onPressed: () => _openWorkerContact(message: false),
                            icon: const Icon(Icons.call_rounded),
                            label: Text(AirwayText.tr('Call professional', 'प्रोफ़ेशनल को कॉल करें')),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => _openWorkerContact(message: true),
                            icon: const Icon(Icons.sms_rounded),
                            label: Text(AirwayText.tr('SMS', 'SMS')),
                          ),
                        ]),
                      )
                    else if (!_terminal && _error == null && _tracking['worker_contact_available_at'] != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Text(
                          AirwayText.tr('Call and SMS available from ${moneyDate(_tracking['worker_contact_available_at'])}', 'कॉल और SMS ${moneyDate(_tracking['worker_contact_available_at'])} से उपलब्ध होंगे।'),
                          style: TextStyle(color: _muted, fontSize: 11, height: 1.4),
                        ),
                      )
                    else
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Text(AirwayText.tr('Your contact details stay private. Contact AIRway Support if you need help.', 'आपकी संपर्क जानकारी निजी रहती है। मदद के लिए AIRway सपोर्ट से संपर्क करें।'),
                            style: TextStyle(color: _muted, fontSize: 11, height: 1.4)),
                      ),
                    if ((_tracking['worker_qualification']?.toString() ?? '').isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Text(AirwayText.tr('Qualification: ${_tracking['worker_qualification']}', 'योग्यता: ${_tracking['worker_qualification']}'),
                            style: const TextStyle(color: _muted, fontSize: 12)),
                      ),
                    if ((_tracking['worker_bio']?.toString() ?? '').isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(_tracking['worker_bio'].toString(),
                            style: const TextStyle(color: _muted, fontSize: 12, height: 1.4)),
                      ),
                    if ((_tracking['worker_completed_jobs'] ?? 0) > 0)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(AirwayText.tr('${_tracking['worker_completed_jobs']} completed AIRway jobs', 'AIRway पर ${_tracking['worker_completed_jobs']} काम पूरे किए'),
                            style: const TextStyle(color: _muted, fontSize: 12)),
                      ),
                    for (final service in (_tracking['worker_verified_services'] as List? ?? const []))
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(service['service']?.toString() ?? '',
                              style: const TextStyle(fontWeight: FontWeight.w700, color: _ink)),
                          if ((service['verified_skills'] as List? ?? const []).isNotEmpty)
                            Text(AirwayText.tr('Verified skills: ${(service['verified_skills'] as List).join(', ')}', 'वेरिफ़ाइड कौशल: ${(service['verified_skills'] as List).join(', ')}'),
                                style: const TextStyle(color: _muted, fontSize: 12)),
                        ]),
                      ),
                  ]),
                ),
                const SizedBox(height: 12),
                CustomerPanel(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Text(t('Service timeline', 'सेवा के चरण'), style: CustomerUi.heading),
                  const SizedBox(height: 6),
                  for (var i = 0; i < milestones.length; i++)
                    if (!_terminal || milestones[i].$2)
                      _step(milestones[i].$1, milestones[i].$2, moneyDate(milestones[i].$3), i == next),
                  if (stopped) _step(_statusText, false, '', true),
                ])),
                if (!_terminal) Padding(padding: const EdgeInsets.only(top: 12),
                  child: Text(t('Refreshes every 20 seconds', 'हर 20 सेकंड में अपडेट होता है'),
                      textAlign: TextAlign.center, style: CustomerUi.detail)),
              ],
            ],
          ),
        ),
      )),
    );
  }

  Widget _step(String title, bool complete, String time, bool current) {
    final color = complete ? _green : current ? CustomerUi.amber : _muted;
    return Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Row(children: [
      AnimatedContainer(duration: CustomerUi.motion(context), padding: const EdgeInsets.all(5),
        decoration: BoxDecoration(color: color.withValues(alpha: .09), shape: BoxShape.circle),
        child: Icon(complete ? Icons.check_rounded : current ? Icons.schedule : Icons.circle_outlined,
            size: 16, color: color)),
      const SizedBox(width: 10),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: CustomerUi.title.copyWith(color: complete ? _ink : color)),
        if (time.isNotEmpty) Text(time, style: CustomerUi.detail),
      ])),
    ]));
  }
}
