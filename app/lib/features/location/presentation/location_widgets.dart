import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:latlong2/latlong.dart' show LatLng;

import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/theme/airway_colors.dart';

abstract final class LocationLook {
  static const forest = Color(0xFF163E32);
  static const paper = Color(0xFFFCFAF6);
  static const muted = Color(0xFF52655D);
  static const honey = Color(0xFFECC28C);
  static const outline = Color(0xFFDFE6DF);
  static const soft = AirwayColors.primarySoft;
  static const title = TextStyle(
    color: forest, fontSize: 19, fontWeight: FontWeight.w800, letterSpacing: -.4,
  );

  static Duration motion(BuildContext context, [int ms = 200]) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : Duration(milliseconds: ms);
}

const initialMapCenter = LatLng(24.93, 75.59);

LatLng? addressPoint(Map? data) {
  final lat = double.tryParse('${data?['latitude']}');
  final lon = double.tryParse('${data?['longitude']}');
  if (lat == null || lon == null || !lat.isFinite || !lon.isFinite ||
      lat.abs() > 90 || lon.abs() > 180) return null;
  return LatLng(lat, lon);
}

class ServicePin {
  const ServicePin(this.point, this.address);
  final LatLng point;
  final String address;
}

String addressLabel(Object? label) => switch (label) {
  'home' => AirwayText.tr('Home', 'घर'),
  'work' => AirwayText.tr('Work', 'ऑफ़िस'),
  _ => AirwayText.tr('Other', 'अन्य'),
};

IconData addressIcon(Object? label) => switch (label) {
  'home' => Icons.home_outlined,
  'work' => Icons.business_center_outlined,
  _ => Icons.place_outlined,
};

String addressText(Map address, {bool landmark = true}) => [
  address['house_details'], address['full_address'], if (landmark) address['landmark'],
].map((part) => part?.toString().trim() ?? '').where((s) => s.isNotEmpty).toSet().join(', ');

/// A compact route illustration leaves the full left side clear for the title.
class _RouteArt extends CustomPainter {
  const _RouteArt(this.progress);
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..color = Colors.white.withValues(alpha: .08)
      ..strokeWidth = 6;
    canvas.translate(size.width - 166, 0);
    for (final x in [5.0, 56.0, 110.0, 160.0]) {
      canvas.drawLine(Offset(x, -14), Offset(x + 54, 136), pen);
    }
    for (final y in [0.0, 46.0, 92.0]) {
      canvas.drawLine(Offset(22, y + 58), Offset(182, y), pen);
    }
    pen
      ..color = LocationLook.honey
      ..strokeWidth = 2.5;
    final route = Path()
      ..moveTo(54, 111)
      ..cubicTo(46, 58, 106, 91, 97, 64)
      ..quadraticBezierTo(92, 48, 125, 37);
    for (final metric in route.computeMetrics()) {
      for (var start = 0.0; start < metric.length * progress; start += 9) {
        canvas.drawPath(metric.extractPath(start, start + 3.5), pen);
      }
    }
    pen.style = PaintingStyle.fill;
    if (progress < .86) return;
    canvas.drawCircle(const Offset(125, 37), 8, pen);
    canvas.drawCircle(const Offset(125, 37), 4, pen..color = LocationLook.forest);
  }

  @override
  bool shouldRepaint(_RouteArt oldDelegate) => oldDelegate.progress != progress;
}

class LocationHeader extends StatelessWidget {
  const LocationHeader({super.key, required this.title, this.bottom, this.locked = false, this.short = false});

  final String title;
  final Widget? bottom;
  final bool locked;
  final bool short;

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom;
    final compact = height < 540;
    final searchOnly = bottom != null && (short || height < 260);
    final back = IconButton(
      tooltip: MaterialLocalizations.of(context).backButtonTooltip,
      style: IconButton.styleFrom(
        backgroundColor: Colors.white.withValues(alpha: .12), foregroundColor: Colors.white,
      ),
      onPressed: locked ? null : () => Navigator.maybePop(context),
      icon: const Icon(Icons.arrow_back_rounded),
    );
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(colors: [LocationLook.forest, AirwayColors.primary]),
        ),
        child: SafeArea(
          bottom: false,
          child: ClipRect(
            child: TweenAnimationBuilder<double>(
              duration: LocationLook.motion(context, 580),
              curve: Curves.easeOutCubic,
              tween: Tween(begin: MediaQuery.disableAnimationsOf(context) ? 1.0 : 0.0, end: 1.0),
              builder: (_, progress, child) => CustomPaint(painter: _RouteArt(progress), child: child),
              child: Center(
                heightFactor: 1,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 640),
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(16, compact ? 2 : 10, 16, compact ? 8 : 18),
                    child: searchOnly
                        ? Row(children: [back, const SizedBox(width: 10), Expanded(child: bottom!)])
                        : Column(mainAxisSize: MainAxisSize.min, children: [
                      Row(children: [
                        back,
                        const SizedBox(width: 12),
                        Expanded(child: Text(title, style: const TextStyle(
                          color: Colors.white, fontWeight: FontWeight.w700,
                          fontSize: 21, letterSpacing: -.5,
                        ))),
                        const SizedBox(width: 42),
                      ]),
                      if (bottom != null) ...[
                        SizedBox(height: compact ? 4 : 14),
                        bottom!,
                      ],
                    ]),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class LocationButton extends StatelessWidget {
  const LocationButton({
    super.key, required this.text, required this.onPressed,
    this.busy = false, this.icon = Icons.arrow_forward_rounded,
  });

  final String text;
  final VoidCallback? onPressed;
  final bool busy;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return FilledButton(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 56),
        backgroundColor: LocationLook.forest,
        disabledBackgroundColor: LocationLook.soft,
        disabledForegroundColor: LocationLook.muted,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      onPressed: busy ? null : onPressed,
      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        Flexible(child: Text(text, textAlign: TextAlign.center,
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16))),
        const SizedBox(width: 10),
        if (busy)
          const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
        else
          Icon(icon, size: 20),
      ]),
    );
  }
}

class PlaceIcon extends StatelessWidget {
  const PlaceIcon(this.icon, {super.key, this.active = false});
  final IconData icon;
  final bool active;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
    duration: LocationLook.motion(context),
    width: 44, height: 44,
    decoration: BoxDecoration(
      color: active ? LocationLook.forest : LocationLook.soft,
      borderRadius: BorderRadius.circular(15),
    ),
    child: Icon(icon, color: active ? Colors.white : LocationLook.forest, size: 23),
  );
}

/// Used by the address book, booking flow and cart. Active and default are
/// intentionally different: a booking can use a different service address.
class ServiceAddressCard extends StatelessWidget {
  const ServiceAddressCard({
    super.key, required this.address, required this.onTap,
    this.selected = false, this.trailing, this.busy = false,
  });

  final Map<String, dynamic> address;
  final VoidCallback? onTap;
  final bool selected;
  final Widget? trailing;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final label = address['label'];
    final hasPin = addressPoint(address) != null;
    final outside = address['is_serviceable'] == false;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(20),
      side: BorderSide(width: selected ? 1.6 : 1,
          color: selected ? AirwayColors.primary : LocationLook.outline),
    );
    return Semantics(
      selected: selected,
      child: Material(
        color: selected ? const Color(0xFFF2F7F1) : Colors.white,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: busy ? null : onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 16, 6, 16),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              PlaceIcon(addressIcon(label), active: selected),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                  Text(addressLabel(label), style: const TextStyle(
                    color: LocationLook.forest, fontSize: 17, fontWeight: FontWeight.w800,
                  )),
                  if (address['is_default'] == true)
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: const Color(0xFFDCEBDE), borderRadius: BorderRadius.circular(8),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        child: Text(t('Default', 'डिफ़ॉल्ट'), style: const TextStyle(
                          color: LocationLook.forest, fontSize: 12, fontWeight: FontWeight.w700,
                        )),
                      ),
                    ),
                ]),
                const SizedBox(height: 6),
                Text(addressText(address, landmark: false),
                    style: const TextStyle(color: AirwayColors.ink, height: 1.4)),
                if ((address['landmark']?.toString().trim() ?? '').isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text('${address['landmark']}', style: const TextStyle(
                    fontSize: 13, height: 1.35, color: LocationLook.muted,
                  )),
                ],
                if (!hasPin || outside) ...[
                  const SizedBox(height: 8),
                  Text(!hasPin ? t('Map pin needed', 'मैप पर पिन लगाएँ')
                      : t('Outside current coverage', 'फ़िलहाल सेवा क्षेत्र से बाहर'),
                    style: const TextStyle(color: Color(0xFF8A5324), fontWeight: FontWeight.w600)),
                ],
              ])),
              if (busy)
                const Padding(padding: EdgeInsets.all(12),
                    child: SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)))
              else
                trailing ?? Padding(
                  padding: const EdgeInsets.all(10),
                  child: Icon(selected ? Icons.check_circle_rounded : Icons.radio_button_unchecked,
                      color: selected ? AirwayColors.primary : LocationLook.muted),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}
