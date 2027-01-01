import 'package:airway/core/localization/airway_text.dart';
import 'package:flutter/material.dart';
import 'package:airway/features/catalog/data/catalog_api.dart';
import 'package:airway/features/catalog/data/vehicle_models.dart';
import 'package:airway/features/booking/data/booking_api.dart';
import 'package:airway/features/booking/data/booking_models.dart';

class CarWashVehicleScreen extends StatefulWidget {
  final Map<String, List<Map<String, dynamic>>> vehicleTypeSteps;
  final String? initialVehicleType;
  final Future<void> Function(BuildContext vehicleContext, Map<String, dynamic> answers)? onContinue;

  const CarWashVehicleScreen({
    super.key,
    this.vehicleTypeSteps = const {},
    this.initialVehicleType,
    this.onContinue,
  });

  @override
  State<CarWashVehicleScreen> createState() => _CarWashVehicleScreenState();
}

class _CarWashVehicleScreenState extends State<CarWashVehicleScreen> {
  static const _green = Color(0xFF315C46);
  static const _ink = Color(0xFF1E2923);
  static const _muted = Color(0xFF748078);
  static const _line = Color(0xFFEAE6DE);

  String? _vehicleType;
  String? _vehicleClass;
  List<CustomerVehicle> _savedVehicles = [];
  bool _loadingSaved = true;
  bool _saving = false;
  Map<String, DateTime> _lastCompletedWashByVehicle = {};

  @override
  void initState() {
    super.initState();
    if (widget.initialVehicleType != null) {
      _vehicleType = widget.initialVehicleType;
    }
    _loadSavedVehicles();
  }

  Future<void> _loadSavedVehicles() async {
    try {
      final results = await Future.wait([
        CatalogApi.listSavedVehicles(),
        BookingApi.listBookings(status: BookingStatus.completed),
      ]);
      final vehicles = results[0] as List<CustomerVehicle>;
      final bookings = results[1] as List<Booking>;
      final lastWashDates = <String, DateTime>{};
      for (final booking in bookings) {
        if (!booking.serviceTitle.toLowerCase().contains('wash')) continue;
        final completedAt = booking.completedAt ??
            booking.assignment?.completedAt ??
            (booking.statusHistory.where((entry) =>
              entry.toStatus.toLowerCase() == BookingStatus.completed).isEmpty
                ? null
                : booking.statusHistory.where((entry) =>
                    entry.toStatus.toLowerCase() == BookingStatus.completed)
                    .last.createdAt);
        if (completedAt == null) continue;
        final answers = booking.customerAnswers;
        String? kind = answers['vehicle_kind']?.toString().toLowerCase();
        String? bodyType = (answers['vehicle_type'] ??
                answers['vehicle_type_label'])?.toString();
        // Older bookings may not have category answers populated; retain a
        // safe fallback to configured form responses where those fields exist.
        for (final response in booking.formResponses) {
          final key = response.fieldKey.toLowerCase();
          final label = response.fieldLabel.toLowerCase();
          final value = response.value?.toString().trim();
          if (value == null || value.isEmpty) continue;
          if (kind == null &&
              (key.contains('vehicle_kind') || label.contains('vehicle type'))) {
            kind = value.toLowerCase();
          }
          if (bodyType == null &&
              (key == 'vehicle_type' || key == 'vehicle_type_label' ||
               label.contains('vehicle size') || label.contains('body type'))) {
            bodyType = value;
          }
        }
        if (kind == null || bodyType == null) continue;
        final type = kind.contains('bike') || kind.contains('scooter') ||
                kind.contains('motorcycle') ? 'bike' : 'car';
        final key = _vehicleHistoryKey(type, bodyType);
        final previous = lastWashDates[key];
        if (previous == null || completedAt.isAfter(previous)) {
          lastWashDates[key] = completedAt;
        }
      }
      if (!mounted) return;
      setState(() {
        _savedVehicles = widget.initialVehicleType == null
            ? vehicles
            : vehicles.where((vehicle) =>
                vehicle.vehicleType == widget.initialVehicleType).toList();
        _lastCompletedWashByVehicle = lastWashDates;
        _loadingSaved = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingSaved = false);
    }
  }

  String _vehicleHistoryKey(String type, String bodyType) =>
      '${type.toLowerCase()}|${bodyType.trim().toLowerCase()}';

  String _formatWashDate(DateTime date) {
    final local = date.toLocal();
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${local.day} ${months[local.month - 1]} ${local.year}';
  }

  void _selectType(String type) {
    if (_saving) return;
    setState(() {
      _vehicleType = type;
      _vehicleClass = null;
    });
  }

  Future<void> _selectSavedVehicle(CustomerVehicle vehicle) async {
    if (_saving) return;
    setState(() {
      _vehicleType = vehicle.vehicleType;
      _vehicleClass = vehicle.vehicleClass.isNotEmpty
          ? vehicle.vehicleClass
          : null;
    });
    if (_vehicleClass == null || _vehicleClass!.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please choose this vehicle\'s body type first.')),
      );
      return;
    }
    await _continue();
  }

  void _selectVehicleClass(String value) {
    if (_saving) return;
    setState(() {
      _vehicleClass = value;
    });
  }

  Future<void> _continue() async {
    if (_saving) return;
    final type = _vehicleType;
    final bodyType = _vehicleClass;
    if (type == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Please select Car or Bike first.', 'पहले कार या बाइक चुनें।'))),
      );
      return;
    }
    if (bodyType == null || bodyType.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Please select your vehicle body type to see the correct packages.', 'सही पैकेज देखने के लिए वाहन का प्रकार चुनें।'))),
      );
      return;
    }

    // Body type is a saved vehicle detail. Keep one saved entry per type/body
    // combination; make/model and default-vehicle data remain untouched for
    // future Mechanical Service flows.
    final alreadySaved = _savedVehicles.any((vehicle) =>
      vehicle.vehicleType == type &&
      vehicle.vehicleClass.trim().toLowerCase() == bodyType.trim().toLowerCase());
    if (!alreadySaved) {
      setState(() => _saving = true);
      try {
        final savedVehicle = await CatalogApi.saveVehicle(
          vehicleType: type,
          vehicleClass: bodyType,
          isDefault: false,
        );
        _savedVehicles = [..._savedVehicles, savedVehicle];
      } catch (e) {
        if (!mounted) return;
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AirwayText.tr('Could not save this vehicle. Please try again.', 'वाहन सेव नहीं हुआ। फिर से कोशिश करें।'))),
        );
        return;
      }
      if (!mounted) return;
      setState(() => _saving = false);
    }

    final answers = <String, dynamic>{
      'vehicle_kind': type == 'car' ? 'Car' : 'Bike',
      'vehicle_type': bodyType,
      'vehicle_type_label': bodyType,
    };
    final onContinue = widget.onContinue;
    if (onContinue != null) {
      setState(() => _saving = true);
      try {
        await onContinue(context, answers);
      } finally {
        if (mounted) setState(() => _saving = false);
      }
    } else {
      Navigator.pop(context, answers);
    }
  }

  List<Map<String, String>> _vehicleClassOptions() {
    final steps = widget.vehicleTypeSteps[_vehicleType] ?? const [];
    final matchingSteps = steps.where((step) => step['key']?.toString() == 'vehicle_type');
    final options = matchingSteps.isNotEmpty ? matchingSteps.first['options'] : null;
    if (options is List && options.isNotEmpty) {
      final mapped = options.map((item) {
        if (item is Map) {
          final value = item['value']?.toString() ?? item['label']?.toString() ?? '';
          return {'value': value, 'label': item['label']?.toString() ?? value};
        }
        final value = item.toString();
        return {'value': value, 'label': value};
      }).where((item) => item['value']!.isNotEmpty).toList();
      if (_vehicleClass != null &&
          mapped.every((item) => item['value'] != _vehicleClass)) {
        mapped.insert(0, {'value': _vehicleClass!, 'label': _vehicleClass!});
      }
      return mapped;
    }
    final fallback = _vehicleType == 'car'
        ? const ['Hatchback', 'Sedan', 'Compact SUV', 'SUV – 5 Seater', 'SUV – 7 Seater', 'MUV / MPV', 'Luxury Car', 'Luxury SUV']
        : const ['Scooter', 'Motorcycle'];
    return fallback.map((value) => {'value': value, 'label': value}).toList();
  }

  Widget _choice({
    required String title,
    required String subtitle,
    required IconData icon,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 18, horizontal: 12),
          decoration: BoxDecoration(
            color: selected ? const Color(0xFFEAF1EA) : Colors.white,
            border: Border.all(color: selected ? _green : _line, width: selected ? 2 : 1),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            children: [
              Icon(icon, size: 34, color: selected ? _green : _muted),
              const SizedBox(height: 8),
              Text(title, style: const TextStyle(fontWeight: FontWeight.w800, color: _ink)),
              Text(subtitle, style: const TextStyle(fontSize: 11, color: _muted)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sectionTitle(String title, String subtitle) => Padding(
    padding: const EdgeInsets.only(top: 22, bottom: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: _ink)),
        const SizedBox(height: 3),
        Text(subtitle, style: const TextStyle(fontSize: 12, color: _muted)),
      ],
    ),
  );

  // Wikimedia Commons image fallbacks; admin-uploaded catalogue images take priority.
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFFAFAF8),
      appBar: AppBar(title: Text(AirwayText.tr('Your vehicle', 'आपका वाहन')), backgroundColor: Colors.white),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 24),
        children: [
          Text(AirwayText.tr('Which vehicle needs cleaning?', 'किस वाहन की सफ़ाई चाहिए?'), style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: _ink)),
          const SizedBox(height: 6),
          Text(AirwayText.tr('Choose your car body type or two-wheeler type to see matching services.', 'सही सेवाएँ देखने के लिए कार या दोपहिया वाहन का प्रकार चुनें।'), style: TextStyle(color: _muted, fontSize: 13)),
          if (_loadingSaved) const LinearProgressIndicator(minHeight: 2),
          if (_savedVehicles.any((vehicle) => _lastCompletedWashByVehicle.containsKey(
                _vehicleHistoryKey(vehicle.vehicleType, vehicle.vehicleClass)))) ...[
            _sectionTitle('Your vehicles', 'Choose a vehicle you have used for a completed wash.'),
            ..._savedVehicles.where((vehicle) => _lastCompletedWashByVehicle.containsKey(
              _vehicleHistoryKey(vehicle.vehicleType, vehicle.vehicleClass))).map((vehicle) {
              final lastWash = _lastCompletedWashByVehicle[
                _vehicleHistoryKey(vehicle.vehicleType, vehicle.vehicleClass)]!;
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  tileColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(13),
                    side: const BorderSide(color: _line),
                  ),
                  leading: Icon(
                    vehicle.vehicleType == 'car' ? Icons.directions_car : Icons.two_wheeler,
                    color: _green,
                  ),
                  title: Text(
                    vehicle.vehicleClass.isEmpty
                      ? (vehicle.vehicleType == 'car' ? 'Car' : 'Bike')
                      : vehicle.vehicleClass,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(AirwayText.tr('Last wash: ${_formatWashDate(lastWash)}', 'पिछली सफ़ाई: ${_formatWashDate(lastWash)}')),
                  onTap: () => _selectSavedVehicle(vehicle),
                ),
              );
            }),
          ],
          const SizedBox(height: 16),
          if (widget.initialVehicleType == null)
            Row(children: [
              _choice(title: 'Car', subtitle: 'Four-wheeler', icon: Icons.directions_car_filled, selected: _vehicleType == 'car', onTap: () => _selectType('car')),
              const SizedBox(width: 12),
              _choice(title: 'Bike', subtitle: 'Two-wheeler', icon: Icons.two_wheeler, selected: _vehicleType == 'bike', onTap: () => _selectType('bike')),
            ]),
          if (_vehicleType != null) ...[
            _sectionTitle(
              _vehicleType == 'car' ? 'Choose your car body type' : 'Choose your two-wheeler type',
              'Select the closest match. This is enough to show the right starting price.',
            ),
            SizedBox(
              height: 148,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _vehicleClassOptions().length,
                separatorBuilder: (_, __) => const SizedBox(width: 10),
                itemBuilder: (_, index) {
                  final option = _vehicleClassOptions()[index];
                  final value = option['value']!;
                  final selected = _vehicleClass == value;
                  return InkWell(
                    onTap: () => _selectVehicleClass(value),
                    borderRadius: BorderRadius.circular(14),
                    child: Container(
                      width: 132,
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        border: Border.all(color: selected ? _green : _line, width: selected ? 2 : 1),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Column(
                        children: [
                          Expanded(
                            child: ColoredBox(
                              color: Colors.white,
                              child: _vehicleType == 'bike'
                                  ? Center(child: Icon(
                                      value.toLowerCase().contains('scooter')
                                          ? Icons.electric_moped_outlined
                                          : Icons.two_wheeler,
                                      color: selected ? _green : _muted, size: 56,
                                    ))
                                  : CustomPaint(
                                      painter: _VehicleBodyPainter(value, selected),
                                      child: const SizedBox.expand(),
                                    ),
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(option['label']!, textAlign: TextAlign.center, maxLines: 2,
                            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: _ink)),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),

            const SizedBox(height: 12),
          ],
          const SizedBox(height: 14),
          FilledButton(
            onPressed: _vehicleType == null || _saving ? null : _continue,
            style: FilledButton.styleFrom(backgroundColor: _green, padding: const EdgeInsets.symmetric(vertical: 16)),
            child: Text(_saving ? 'Please wait…' : 'Continue to services'),
          ),
        ],
      ),
    );
  }
}


class _VehicleBodyPainter extends CustomPainter {
  final String bodyType;
  final bool selected;
  const _VehicleBodyPainter(this.bodyType, this.selected);

  @override
  void paint(Canvas canvas, Size size) {
    final fill = Paint()..color = selected ? const Color(0xFF315C46) : const Color(0xFF89968D);
    final glass = Paint()..color = const Color(0xFFEAF0EC);
    final wheel = Paint()..color = const Color(0xFF34413A);
    final w = size.width;
    final h = size.height;
    final kind = bodyType.toLowerCase();
    double roofStart = 0.30, roofEnd = 0.68, roofHeight = 0.30;
    if (kind.contains('sedan')) { roofStart = 0.28; roofEnd = 0.68; roofHeight = 0.29; }
    if (kind.contains('hatch')) { roofStart = 0.34; roofEnd = 0.70; roofHeight = 0.27; }
    if (kind.contains('compact')) { roofStart = 0.29; roofEnd = 0.70; roofHeight = 0.23; }
    if (kind.contains('suv') || kind.contains('luxury')) { roofStart = 0.25; roofEnd = 0.72; roofHeight = 0.19; }
    if (kind.contains('muv') || kind.contains('mpv') || kind.contains('7')) { roofStart = 0.20; roofEnd = 0.78; roofHeight = 0.18; }
    final baseY = h * 0.72;
    final roofY = h * roofHeight;
    final path = Path()
      ..moveTo(w * 0.08, baseY)
      ..lineTo(w * 0.14, h * 0.54)
      ..quadraticBezierTo(w * 0.18, h * 0.49, w * roofStart, roofY + h * 0.12)
      ..quadraticBezierTo(w * 0.43, roofY, w * roofEnd, roofY + h * 0.12)
      ..lineTo(w * 0.86, h * 0.53)
      ..lineTo(w * 0.94, h * 0.59)
      ..lineTo(w * 0.96, baseY)
      ..close();
    canvas.drawPath(path, fill);
    final windowPath = Path()
      ..moveTo(w * (roofStart + 0.035), roofY + h * 0.15)
      ..lineTo(w * (roofEnd - 0.025), roofY + h * 0.15)
      ..lineTo(w * 0.79, h * 0.53)
      ..lineTo(w * 0.20, h * 0.53)
      ..close();
    canvas.drawPath(windowPath, glass);
    canvas.drawCircle(Offset(w * 0.28, baseY), h * 0.13, wheel);
    canvas.drawCircle(Offset(w * 0.75, baseY), h * 0.13, wheel);
    final hub = Paint()..color = const Color(0xFFDDE3DE);
    canvas.drawCircle(Offset(w * 0.28, baseY), h * 0.055, hub);
    canvas.drawCircle(Offset(w * 0.75, baseY), h * 0.055, hub);
  }

  @override
  bool shouldRepaint(covariant _VehicleBodyPainter oldDelegate) =>
      oldDelegate.bodyType != bodyType || oldDelegate.selected != selected;
}
