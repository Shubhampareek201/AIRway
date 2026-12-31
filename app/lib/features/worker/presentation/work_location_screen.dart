import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/features/location/presentation/location_selection_screen.dart';
import 'package:airway/features/location/presentation/location_widgets.dart'
    show ServicePin;
import 'package:airway/features/location/data/location_api.dart';

import '../data/worker_api.dart';
import 'worker_ui.dart';

class WorkLocationScreen extends StatefulWidget {
  const WorkLocationScreen({super.key});
  @override
  State<WorkLocationScreen> createState() => _WorkLocationState();
}

class _WorkLocationState extends State<WorkLocationScreen> {
  final address = TextEditingController();
  final landmark = TextEditingController();
  Map<String, dynamic>? data;
  ServicePin? draft;
  bool busy = false;
  String? error;
  String? coverage;

  @override
  void initState() {
    super.initState();
    refresh();
  }

  @override
  void dispose() {
    address.dispose();
    landmark.dispose();
    super.dispose();
  }

  Future<void> refresh({bool submit = false}) async {
    if (busy) return;
    final t = AirwayText.tr;
    final point = draft?.point;
    if (submit && (point == null || address.text.trim().isEmpty)) {
      setState(() => error = t('Enter the new address.', 'नया पता लिखें।'));
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final result = await WorkerApi.workLocation(
        submit && point != null
            ? {
                'latitude': point.latitude.toStringAsFixed(6),
                'longitude': point.longitude.toStringAsFixed(6),
                'address': address.text.trim(),
                'landmark': landmark.text.trim(),
              }
            : null,
      );
      if (!mounted) return;
      data = result;
      if (submit || result['request']?['status'] == 'pending') {
        draft = null;
        address.clear();
        landmark.clear();
      }
    } catch (_) {
      if (mounted) {
        error = submit
            ? t(
                'Could not confirm your request. Refresh to check its status before retrying.',
                'अनुरोध की पुष्टि नहीं हुई। फिर भेजने से पहले रीफ़्रेश करें।',
              )
            : t(
                'Could not load your location. Try refreshing.',
                'लोकेशन लोड नहीं हुई। रीफ़्रेश करें।',
              );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> choose({bool gps = false}) async {
    final t = AirwayText.tr;
    final lat = double.tryParse('${data?['latitude']}');
    final lon = double.tryParse('${data?['longitude']}');
    final current = lat != null && lon != null ? LatLng(lat, lon) : null;
    final pin = await Navigator.push<ServicePin>(
      context,
      MaterialPageRoute(
        builder: (_) => LocationSelectionScreen(
          pinOnly: true,
          startWithGps: gps,
          initialLocation: draft?.point ?? current,
          initialAddress: draft != null
              ? address.text
              : data?['address']?.toString() ?? '',
        ),
      ),
    );
    if (!mounted || pin == null) return;
    if (current != null &&
        current.latitude.toStringAsFixed(6) ==
            pin.point.latitude.toStringAsFixed(6) &&
        current.longitude.toStringAsFixed(6) ==
            pin.point.longitude.toStringAsFixed(6)) {
      setState(
        () => error = t(
          'This is your current pin. Select a different location.',
          'यह आपका मौजूदा पिन है। दूसरी जगह चुनें।',
        ),
      );
      return;
    }
    setState(() {
      error = null;
      coverage = null;
      address.text = pin.address;
      landmark.clear();
      draft = pin;
    });
    try {
      final info = await LocationApi.coverage(
        pin.point.latitude,
        pin.point.longitude,
      );
      if (!mounted || draft != pin) return;
      setState(
        () => coverage =
            info['zone_name']?.toString() ??
            t(
              'Outside a listed area. AIRway will check nearby coverage.',
              'यह क्षेत्र सूची में नहीं है। AIRway आसपास की उपलब्धता जाँचेगा।',
            ),
      );
    } catch (_) {
      if (mounted && draft == pin) {
        setState(
          () => coverage = t(
            'Coverage will be checked during review.',
            'मंज़ूरी से पहले क्षेत्र की जाँच होगी।',
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final request = data?['request'];
    final status = request?['status'];
    final pending = status == 'pending';
    return WorkerPage(
      appBar: AppBar(
        title: Text(t('Work location', 'काम की लोकेशन')),
        actions: [
          IconButton(
            onPressed: busy ? null : () => refresh(),
            tooltip: t('Refresh', 'रीफ़्रेश करें'),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (busy) const LinearProgressIndicator(),
            if (data != null) ...[
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(15),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      WorkerIntro(
                        Icons.location_on_outlined,
                        t('Registered work pin', 'काम का रजिस्टर्ड पिन'),
                        [data?['area'], data?['address']]
                            .whereType<String>()
                            .where((v) => v.trim().isNotEmpty)
                            .join(' · '),
                      ),
                      if (data?['latitude'] != null)
                        WorkerInfo(
                          Icons.radar,
                          t('40 km service radius', '40 किमी का कार्य क्षेत्र'),
                        ),
                      const SizedBox(height: 5),
                      Text(
                        t(
                          'Your current pin stays active until approval. Accepted visits stay on your schedule.',
                          'मंज़ूरी तक मौजूदा पिन लागू रहेगा। पहले से स्वीकार किए काम नहीं बदलेंगे।',
                        ),
                        style: WorkerLook.small,
                      ),
                    ],
                  ),
                ),
              ),
              if (request != null)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        WorkerTag(
                          switch (status) {
                            'approved' => t('Approved', 'मंज़ूर'),
                            'rejected' => t('Declined', 'अस्वीकृत'),
                            _ => t('Pending approval', 'मंज़ूरी बाकी है'),
                          },
                          color: status == 'approved'
                              ? WorkerLook.green
                              : WorkerLook.amber,
                        ),
                        const SizedBox(height: 7),
                        Text(
                          request['address'].toString(),
                          style: WorkerLook.title,
                        ),
                        if (request['admin_note']?.toString().isNotEmpty ==
                            true)
                          Text(
                            request['admin_note'].toString(),
                            style: WorkerLook.small,
                          ),
                      ],
                    ),
                  ),
                ),
              if (!pending) ...[
                const SizedBox(height: 6),
                OutlinedButton.icon(
                  onPressed: busy ? null : () => choose(),
                  icon: const Icon(Icons.map_outlined),
                  label: Text(
                    t('Change location on map', 'मैप पर लोकेशन बदलें'),
                  ),
                ),
                TextButton.icon(
                  onPressed: busy ? null : () => choose(gps: true),
                  icon: const Icon(Icons.my_location),
                  label: Text(t('Use current location', 'मौजूदा लोकेशन चुनें')),
                ),
                if (draft != null) ...[
                  if (coverage != null)
                    WorkerInfo(Icons.pin_drop_outlined, coverage!),
                  const SizedBox(height: 10),
                  TextField(
                    controller: address,
                    enabled: !busy,
                    maxLength: 500,
                    minLines: 2,
                    maxLines: 4,
                    decoration: InputDecoration(
                      labelText: t('New main address', 'नया मुख्य पता'),
                    ),
                  ),
                  TextField(
                    controller: landmark,
                    enabled: !busy,
                    maxLength: 255,
                    decoration: InputDecoration(
                      labelText: t(
                        'Landmark (optional)',
                        'लैंडमार्क (वैकल्पिक)',
                      ),
                    ),
                  ),
                  FilledButton(
                    onPressed: busy ? null : () => refresh(submit: true),
                    child: Text(t('Send for approval', 'मंज़ूरी के लिए भेजें')),
                  ),
                ],
              ],
            ],
            if (error != null)
              Semantics(
                liveRegion: true,
                child: Text(
                  error!,
                  style: WorkerLook.small.copyWith(color: WorkerLook.amber),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
