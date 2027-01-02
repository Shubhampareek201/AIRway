import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/localization/airway_locale.dart';
import 'guest_service_preview.dart';
import 'package:airway/features/auth/presentation/login_screen.dart';

const _forest = Color(0xFF163E32);
const _ivory = AirwayColors.cream;
const _gold = Color(0xFFECC28C);

class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({super.key});

  @override
  Widget build(BuildContext context) => const AirwayEntrance(welcome: true);
}

class AirwayEntrance extends StatelessWidget {
  const AirwayEntrance({super.key, this.welcome = false});

  final bool welcome;

  @override
  Widget build(BuildContext context) {
    final isHindi = Localizations.localeOf(context).languageCode == 'hi';
    final reduced = MediaQuery.disableAnimationsOf(context);
    final t = AirwayText.tr;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: _forest,
        body: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: RadialGradient(
              center: Alignment(0, -0.45),
              radius: 0.92,
              colors: [AirwayColors.primary, _forest],
            ),
          ),
          child: SafeArea(
            child: LayoutBuilder(builder: (context, bounds) {
              final size = math.min(bounds.maxWidth * .82,
                  (bounds.maxHeight * .43).clamp(175.0, 360.0).toDouble());
              return SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: bounds.maxHeight),
                  child: Center(
                    child: SizedBox(
                      width: math.min(bounds.maxWidth, 470.0),
                      child: TweenAnimationBuilder<double>(
                        tween: Tween(begin: reduced ? 1.0 : 0.0, end: 1.0),
                        duration: Duration(milliseconds: reduced ? 0 : (welcome ? 1050 : 750)),
                        builder: (context, progress, _) {
                          final reveal = const Interval(.25, 1, curve: Curves.easeOutCubic).transform(progress);
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 24),
                            child: Column(mainAxisSize: MainAxisSize.min, children: [
                              CustomPaint(
                                size: Size.square(welcome ? size : 118),
                                painter: _Doorway(progress, welcome),
                              ),
                              const SizedBox(height: 16),
                              Opacity(
                                opacity: reveal,
                                child: Transform.translate(
                                  offset: Offset(0, 12 * (1 - reveal)),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 26),
                                    child: Column(children: [
                                      const FittedBox(
                                        child: Text('AIRway', style: TextStyle(
                                          fontSize: 48, height: 1.12, letterSpacing: -2,
                                          fontWeight: FontWeight.w800, color: _ivory,
                                        )),
                                      ),
                                      if (welcome) ...[
                                        const SizedBox(height: 12),
                                        Text(t('Home services, made simple.', 'घर की सेवाएँ, आसान तरीके से।'),
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(fontSize: 19, height: 1.4, color: _ivory)),
                                        const SizedBox(height: 8),
                                        Text(t('Trusted professionals at your doorstep.', 'आपके घर पर भरोसेमंद प्रोफ़ेशनल।'),
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(fontSize: 15, height: 1.4, color: Color(0xFFC5D9CC))),
                                        SizedBox(height: bounds.maxHeight < 680 ? 26 : 46),
                                        SizedBox(
                                          width: double.infinity,
                                          child: FilledButton.icon(
                                            iconAlignment: IconAlignment.end,
                                            icon: const Icon(Icons.arrow_forward_rounded),
                                            label: Text(t('Get started', 'शुरू करें')),
                                            style: FilledButton.styleFrom(
                                              backgroundColor: _ivory, foregroundColor: _forest,
                                              minimumSize: const Size(0, 58),
                                              textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                                            ),
                                            onPressed: () => Navigator.of(context).push(
                                              MaterialPageRoute<void>(builder: (_) => const LoginScreen())),
                                          ),
                                        ),
                                        const SizedBox(height: 8),
                                        SizedBox(width: double.infinity, child: OutlinedButton(
                                          style: OutlinedButton.styleFrom(
                                            foregroundColor: _ivory, side: const BorderSide(color: _ivory),
                                            minimumSize: const Size(48, 52),
                                          ),
                                          onPressed: () => Navigator.of(context).push(
                                            MaterialPageRoute<void>(builder: (_) => const GuestServicePreview())),
                                          child: Text(t('Browse as guest', 'बिना लॉगिन सेवाएँ देखें')),
                                        )),
                                        const SizedBox(height: 12),
                                        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                                          const Icon(Icons.place_outlined, size: 16, color: _gold),
                                          const SizedBox(width: 5),
                                          Flexible(child: Text(t('Starting in Rawatbhata', 'रावतभाटा से शुरुआत'),
                                            style: const TextStyle(color: _ivory, fontSize: 13))),
                                        ]),
                                        TextButton(
                                          style: TextButton.styleFrom(foregroundColor: _ivory),
                                          onPressed: () async {
                                            try {
                                              await AirwayLocale.saveLanguage(
                                                isHindi ? 'en' : 'hi');
                                            } catch (_) {
                                              // Language remains selected for this session.
                                            }
                                          },
                                          child: Text(t('हिन्दी में देखें', 'View in English'),
                                            style: kIsWeb && !isHindi
                                                ? const TextStyle(fontFamily: 'AirwayDevanagari') : null),
                                        ),
                                      ] else ...[
                                        const SizedBox(height: 28),
                                        SizedBox(width: 74, child: LinearProgressIndicator(
                                          value: reduced ? 1 : null, minHeight: 2,
                                          color: _gold, backgroundColor: AirwayColors.primary)),
                                      ],
                                    ]),
                                  ),
                                ),
                              ),
                            ]),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              );
            }),
          ),
        ),
      ),
    );
  }
}

// The launch mark and the landscape share the same arched doorway.
class _Doorway extends CustomPainter {
  const _Doorway(this.progress, this.landscape);
  final double progress;
  final bool landscape;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 320);
    final paint = Paint()..strokeCap = StrokeCap.round;
    final arch = Path()
      ..moveTo(48, 293)..lineTo(48, 133)
      ..arcToPoint(const Offset(272, 133), radius: const Radius.circular(112))
      ..lineTo(272, 293)..close();
    void fill(Path path, Color color) {
      paint..style = PaintingStyle.fill..color = color;
      canvas.drawPath(path, paint);
    }
    void stroke(Path path, Color color, double width, double fraction) {
      paint..style = PaintingStyle.stroke..strokeWidth = width..color = color;
      for (final metric in path.computeMetrics()) {
        canvas.drawPath(metric.extractPath(0, metric.length * fraction), paint);
      }
    }
    final draw = const Interval(0, .68, curve: Curves.easeInOut).transform(progress);
    final rise = const Interval(.12, 1, curve: Curves.easeOutCubic).transform(progress);
    if (!landscape) {
      stroke(arch, _ivory, 10, draw);
      stroke(Path()..moveTo(23, 98)..lineTo(160, 6)..lineTo(297, 98), _gold, 9, draw);
      stroke(Path()..moveTo(150, 291)..quadraticBezierTo(142, 202, 193, 164), _gold, 8, rise);
      stroke(Path()..moveTo(154, 220)..quadraticBezierTo(120, 150, 217, 139)
        ..quadraticBezierTo(216, 214, 154, 220), _ivory, 8, rise);
      return;
    }
    canvas.save();
    canvas.clipPath(arch, doAntiAlias: true);
    canvas.translate(0, 290 * (1 - rise));
    fill(arch, const Color(0xFFDFE9D7));
    canvas.drawCircle(Offset(199, 93 + 56 * (1 - rise)), 35, paint..color = _gold);
    fill(Path()..moveTo(20, 130)..quadraticBezierTo(90, 95, 175, 171)
      ..quadraticBezierTo(234, 109, 300, 129)..lineTo(300, 310)..lineTo(20, 310),
      const Color(0xFF9BB6A0));
    fill(Path()..moveTo(20, 195)..quadraticBezierTo(180, 208, 303, 148)
      ..lineTo(303, 310)..lineTo(20, 310), AirwayColors.sage);
    for (final x in [65.0, 247.0, 267.0]) {
      canvas.drawOval(Rect.fromCenter(center: Offset(x, 190), width: 29,
        height: x == 247 ? 132 : 98), paint..color = AirwayColors.primary);
    }
    fill(Path()..moveTo(88, 174)..lineTo(144, 122)..lineTo(200, 174)
      ..lineTo(200, 249)..lineTo(88, 249), _ivory);
    canvas.drawRect(const Rect.fromLTRB(199, 174, 237, 249), paint..color = const Color(0xFFDAB68E));
    fill(Path()..moveTo(144, 122)..lineTo(199, 122)..lineTo(246, 177)
      ..lineTo(199, 177), AirwayColors.clay);
    stroke(Path()..moveTo(80, 180)..lineTo(144, 120)..lineTo(205, 180), _forest, 8, 1);
    canvas.drawRRect(RRect.fromLTRBAndCorners(124, 186, 164, 249,
      topLeft: Radius.circular(20), topRight: Radius.circular(20)), paint..style = PaintingStyle.fill..color = _forest);
    canvas.drawCircle(const Offset(155, 222), 2.8, paint..color = _gold);
    for (final x in [96.0, 174.0, 210.0]) {
      canvas.drawRect(Rect.fromLTWH(x, 194, 16, 25), paint..color = AirwayColors.primary);
      canvas.drawRect(Rect.fromLTWH(x + 3, 197, 10, 19), paint..color = _gold);
    }
    fill(Path()..moveTo(124, 249)..lineTo(164, 249)..quadraticBezierTo(157, 275, 228, 300)
      ..lineTo(89, 300)..quadraticBezierTo(136, 271, 124, 249), _ivory);
    for (final x in [52.0, 89.0, 225.0, 266.0]) {
      canvas.drawCircle(Offset(x, 266), x == 89 || x == 225 ? 29 : 49, paint..color = _forest);
    }
    canvas.restore();
    stroke(arch, _gold, 2, draw);
    for (final point in const [Offset(38, 72), Offset(285, 191), Offset(259, 34)]) {
      canvas.save();
      canvas.translate(point.dx, point.dy);
      canvas.scale(rise);
      fill(Path()..moveTo(0, -13)..quadraticBezierTo(1, -1, 10, 0)
        ..quadraticBezierTo(1, 1, 0, 13)..quadraticBezierTo(-1, 1, -10, 0)
        ..quadraticBezierTo(-1, -1, 0, -13), _gold);
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_Doorway old) => old.progress != progress || old.landscape != landscape;
}
