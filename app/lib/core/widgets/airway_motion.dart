import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lottie/lottie.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'customer_ui.dart';

abstract final class AirMotion {
  static bool reduced(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context) || MediaQuery.accessibleNavigationOf(context);

  static Duration time(BuildContext context, [int ms = 180]) =>
      reduced(context) ? Duration.zero : Duration(milliseconds: ms);

  static void selection(BuildContext context) {
    if (!reduced(context) && (Theme.of(context).platform == TargetPlatform.android ||
        Theme.of(context).platform == TargetPlatform.iOS)) {
      HapticFeedback.selectionClick();
    }
  }
}

class PaymentCheck extends StatelessWidget {
  const PaymentCheck({super.key});
  @override
  Widget build(BuildContext context) {
    const fallback = Icon(Icons.check_circle_rounded, size: 58, color: CustomerUi.accent);
    return ExcludeSemantics(child: SizedBox.square(dimension: 70, child: AirMotion.reduced(context)
      ? fallback
      : RepaintBoundary(child: Lottie.asset('assets/animations/payment_check.json',
          repeat: false, frameRate: FrameRate.composition,
          errorBuilder: (_, __, ___) => fallback))));
  }
}

/// Bounded animation. Never starts a timer or network request to simulate a match.
class MatchingIcon extends StatelessWidget {
  const MatchingIcon({super.key});
  @override
  Widget build(BuildContext context) {
    const icon = Icon(Icons.person_search_outlined, color: Colors.white, size: 24);
    if (AirMotion.reduced(context)) return icon;
    return RepaintBoundary(child: SizedBox.square(dimension: 44, child: TweenAnimationBuilder<double>(
      duration: const Duration(milliseconds: 2600), tween: Tween(begin: 0, end: 2),
      child: icon,
      builder: (_, value, child) {
        final phase = value == 2 ? 1.0 : value % 1;
        return Stack(alignment: Alignment.center, children: [
          Container(width: 27 + phase * 17, height: 27 + phase * 17, decoration: BoxDecoration(
            shape: BoxShape.circle, border: Border.all(color: Colors.white.withValues(alpha: (1-phase)*.68), width: 2))),
          const CircleAvatar(radius: 16, backgroundColor: Color(0x22FFFFFF)),
          child!,
        ]);
      },
    )));
  }
}

class AirSkeleton extends StatelessWidget {
  const AirSkeleton({super.key});
  @override
  Widget build(BuildContext context) => Semantics(
    label: AirwayText.tr('Loading', 'लोड हो रहा है'), liveRegion: true,
    child: TweenAnimationBuilder<double>(
      duration: AirMotion.time(context, 420), tween: Tween(begin: .45, end: 1),
      builder: (_, value, child) => Opacity(opacity: value, child: child),
      child: ListView(padding: const EdgeInsets.all(16), physics: const NeverScrollableScrollPhysics(), children: [
        for (final h in [128.0, 68.0, 94.0, 94.0]) Container(
          margin: const EdgeInsets.only(bottom: 12), height: h,
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(18), color: CustomerUi.line),
          padding: const EdgeInsets.all(15), alignment: Alignment.topLeft,
          child: const FractionallySizedBox(widthFactor: .46, child: DecoratedBox(
            decoration: BoxDecoration(color: CustomerUi.soft, borderRadius: BorderRadius.all(Radius.circular(8))),
            child: SizedBox(height: 14),
          )),
        ),
      ]),
    ),
  );
}

/// Visual feedback only. The child keeps its own tap, focus and accessibility actions.
class AirLift extends StatefulWidget {
  const AirLift({super.key, required this.child});
  final Widget child;
  @override
  State<AirLift> createState() => _AirLiftState();
}

class _AirLiftState extends State<AirLift> {
  bool hover = false, down = false;
  @override
  Widget build(BuildContext context) {
    if (AirMotion.reduced(context)) return widget.child;
    return MouseRegion(
      onEnter: (_) => setState(() => hover = true), onExit: (_) => setState(() => hover = false),
      child: Listener(
        onPointerDown: (_) => setState(() => down = true),
        onPointerUp: (_) => setState(() => down = false),
        onPointerCancel: (_) => setState(() => down = false),
        child: AnimatedScale(scale: down ? .975 : hover ? 1.012 : 1,
          duration: AirMotion.time(context, 125), curve: Curves.easeOut,
          child: AnimatedContainer(
            duration: AirMotion.time(context, 160),
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), boxShadow: [
              BoxShadow(color: const Color(0xFF173D31).withValues(alpha: down ? .02 : hover ? .12 : .055),
                offset: Offset(0, down ? 1 : 4), blurRadius: down ? 3 : 10),
              const BoxShadow(color: Color(0xAAFFFFFF), offset: Offset(-2, -2), blurRadius: 5),
            ]), child: widget.child)),
      ),
    );
  }
}
