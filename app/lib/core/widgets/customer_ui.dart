import 'package:flutter/material.dart';

import 'package:airway/core/theme/airway_colors.dart';

/// Compact customer screens share the catalogue's white and sage palette.
abstract final class CustomerUi {
  static const accent = AirwayColors.primary;
  static const ink = AirwayColors.text;
  static const sub = Color(0xFF5F6A64);
  static const line = Color(0xFFE3E9E5);
  static const soft = Color(0xFFF5F8F6);
  static const wash = AirwayColors.primarySoft;
  static const amber = Color(0xFF865215);
  static const page = TextStyle(
    color: ink, fontSize: 19, fontWeight: FontWeight.w800, letterSpacing: -.4,
  );
  static const heading = TextStyle(
    color: ink, fontSize: 15, fontWeight: FontWeight.w700, letterSpacing: -.2,
  );
  static const title = TextStyle(
    color: ink, fontSize: 13.5, height: 1.3, fontWeight: FontWeight.w700,
  );
  static const detail = TextStyle(color: sub, fontSize: 12, height: 1.4);
  static const action = TextStyle(
    color: accent, fontSize: 12, fontWeight: FontWeight.w700,
  );
  static Duration motion(BuildContext context, [int ms = 180]) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : Duration(milliseconds: ms);

  static ButtonStyle get primary => FilledButton.styleFrom(
    backgroundColor: accent, foregroundColor: Colors.white,
    minimumSize: const Size(0, 48),
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
    textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
  );

  static AppBar bar(String title, {Widget? leading, List<Widget>? actions}) =>
      AppBar(
        backgroundColor: Colors.white, foregroundColor: ink, centerTitle: false,
        scrolledUnderElevation: 0, elevation: 0, titleSpacing: 4,
        leading: leading, actions: actions,
        title: Text(title, style: page, maxLines: 1, overflow: TextOverflow.ellipsis),
      );

  static Widget frame(Widget child) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 680),
      child: SizedBox(width: double.infinity, child: child),
    ),
  );
}

class CustomerPanel extends StatelessWidget {
  const CustomerPanel({
    super.key, required this.child, this.onTap, this.color = Colors.white,
    this.padding = const EdgeInsets.all(14),
  });

  final Widget child;
  final Color color;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final content = Padding(padding: padding, child: child);
    return Material(
      color: color, clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: CustomerUi.line),
      ),
      child: onTap == null ? content : InkWell(onTap: onTap, child: content),
    );
  }
}

class CustomerIcon extends StatelessWidget {
  const CustomerIcon(this.icon, {super.key, this.large = false});

  final IconData icon;
  final bool large;

  @override
  Widget build(BuildContext context) => Container(
    width: large ? 58 : 36, height: large ? 58 : 36,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: CustomerUi.wash, borderRadius: BorderRadius.circular(large ? 20 : 12),
    ),
    child: Icon(icon, color: CustomerUi.accent, size: large ? 29 : 19),
  );
}

/// Use inside a scrollable, so large system text never traps the action.
class CustomerMessage extends StatelessWidget {
  const CustomerMessage({
    super.key, required this.icon, required this.title, required this.detail,
    required this.action, required this.onPressed,
  });

  final IconData icon;
  final String title;
  final String detail;
  final String action;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 42, horizontal: 22),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      CustomerIcon(icon, large: true),
      const SizedBox(height: 15),
      Text(title, textAlign: TextAlign.center, style: CustomerUi.heading),
      const SizedBox(height: 6),
      Text(detail, textAlign: TextAlign.center, style: CustomerUi.detail),
      const SizedBox(height: 18),
      FilledButton(
        style: CustomerUi.primary, onPressed: onPressed,
        child: Text(action, textAlign: TextAlign.center),
      ),
    ]),
  );
}
