import 'package:flutter/material.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/theme/airway_colors.dart';

abstract final class WorkerLook {
  static const forest = Color(0xFF214735);
  static const green = AirwayColors.primary;
  static const ink = AirwayColors.text;
  static const muted = Color(0xFF656C65);
  static const paper = Color(0xFFF8F9F6);
  static const soft = AirwayColors.primarySoft;
  static const line = AirwayColors.border;
  static const amber = Color(0xFF915919);
  static const heading = TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: ink);
  static const title = TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: ink);
  static const small = TextStyle(fontSize: 12, height: 1.4, color: muted);
  static const corners = BorderRadius.all(Radius.circular(16));
  static const outline = RoundedRectangleBorder(
    borderRadius: corners, side: BorderSide(color: line),
  );
}

/// Keep the compact field-work layout local to worker routes.
class WorkerPage extends StatelessWidget {
  const WorkerPage({super.key, this.appBar, required this.body, this.bottomNavigationBar});

  final PreferredSizeWidget? appBar;
  final Widget body;
  final Widget? bottomNavigationBar;

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context);
    const field = OutlineInputBorder(
      borderRadius: BorderRadius.all(Radius.circular(12)),
      borderSide: BorderSide(color: AirwayColors.borderStrong),
    );
    return Theme(
      data: base.copyWith(
        scaffoldBackgroundColor: WorkerLook.paper,
        dividerColor: WorkerLook.line,
        appBarTheme: base.appBarTheme.copyWith(
          backgroundColor: WorkerLook.paper,
          foregroundColor: WorkerLook.ink,
          surfaceTintColor: Colors.transparent,
          elevation: 0, scrolledUnderElevation: 0,
          titleTextStyle: WorkerLook.heading,
          centerTitle: false,
        ),
        cardTheme: base.cardTheme.copyWith(
          color: Colors.white, elevation: 0, surfaceTintColor: Colors.transparent,
          shape: WorkerLook.outline, margin: const EdgeInsets.only(bottom: 8),
        ),
        listTileTheme: base.listTileTheme.copyWith(
          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
          iconColor: WorkerLook.green, horizontalTitleGap: 10, minLeadingWidth: 24,
          titleTextStyle: WorkerLook.title, subtitleTextStyle: WorkerLook.small,
        ),
        expansionTileTheme: base.expansionTileTheme.copyWith(
          shape: const Border(), collapsedShape: const Border(),
          tilePadding: const EdgeInsets.symmetric(horizontal: 14),
          iconColor: WorkerLook.green, textColor: WorkerLook.green,
        ),
        navigationBarTheme: base.navigationBarTheme.copyWith(
          height: 66, elevation: 0, backgroundColor: Colors.white,
          surfaceTintColor: Colors.transparent, indicatorColor: WorkerLook.soft,
          labelTextStyle: const WidgetStatePropertyAll(
            TextStyle(color: WorkerLook.ink, fontSize: 11, fontWeight: FontWeight.w600),
          ),
          iconTheme: WidgetStateProperty.resolveWith((states) => IconThemeData(
            size: 22, color: states.contains(WidgetState.selected) ? WorkerLook.green : WorkerLook.muted,
          )),
        ),
        inputDecorationTheme: base.inputDecorationTheme.copyWith(
          filled: true, fillColor: Colors.white, isDense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 15),
          border: field, enabledBorder: field,
          focusedBorder: field.copyWith(borderSide: const BorderSide(color: WorkerLook.green, width: 1.5)),
          errorMaxLines: 3, helperMaxLines: 3,
        ),
        filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(
          minimumSize: const Size(48, 46), padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          backgroundColor: WorkerLook.green, foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        )),
        outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(
          minimumSize: const Size(48, 46), padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          foregroundColor: WorkerLook.green, side: const BorderSide(color: AirwayColors.borderStrong),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        )),
        chipTheme: base.chipTheme.copyWith(
          backgroundColor: Colors.white, selectedColor: WorkerLook.soft,
          side: const BorderSide(color: WorkerLook.line),
          labelStyle: WorkerLook.small.copyWith(color: WorkerLook.forest, fontWeight: FontWeight.w600),
          checkmarkColor: WorkerLook.green,
        ),
      ),
      child: Scaffold(
        appBar: appBar,
        body: SafeArea(
          top: appBar == null, bottom: bottomNavigationBar == null,
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: SizedBox.expand(child: body),
            ),
          ),
        ),
        bottomNavigationBar: bottomNavigationBar,
      ),
    );
  }
}

class WorkerActionBar extends StatelessWidget {
  const WorkerActionBar({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: const BoxDecoration(
      color: Colors.white, border: Border(top: BorderSide(color: WorkerLook.line)),
    ),
    child: SafeArea(
      top: false,
      minimum: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Align(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 688),
          child: SizedBox(width: double.infinity, child: child),
        ),
      ),
    ),
  );
}

class WorkerTag extends StatelessWidget {
  const WorkerTag(this.text, {super.key, this.color = WorkerLook.green, this.icon});
  final String text;
  final Color color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
    decoration: BoxDecoration(color: color.withValues(alpha: .09), borderRadius: BorderRadius.circular(10)),
    child: Text.rich(TextSpan(children: [
      if (icon != null) WidgetSpan(
        alignment: PlaceholderAlignment.middle,
        child: Padding(padding: const EdgeInsets.only(right: 4), child: Icon(icon, size: 14, color: color)),
      ),
      TextSpan(text: text),
    ]), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: color)),
  );
}

class WorkerIcon extends StatelessWidget {
  const WorkerIcon(this.icon, {super.key, this.size = 36, this.color = WorkerLook.green});
  final IconData icon;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: size, height: size,
    decoration: BoxDecoration(color: color.withValues(alpha: .09), borderRadius: BorderRadius.circular(12)),
    child: Icon(icon, color: color, size: size * .53),
  );
}

class WorkerIntro extends StatelessWidget {
  const WorkerIntro(this.icon, this.title, this.subtitle, {super.key});
  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      WorkerIcon(icon, size: 40),
      const SizedBox(width: 12),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: WorkerLook.title),
        const SizedBox(height: 3),
        Text(subtitle, style: WorkerLook.small),
      ])),
    ]),
  );
}

class WorkerInfo extends StatelessWidget {
  const WorkerInfo(this.icon, this.text, {super.key, this.lines});
  final IconData icon;
  final String text;
  final int? lines;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(icon, color: WorkerLook.green, size: 17),
      const SizedBox(width: 8),
      Expanded(child: Text(text, maxLines: lines,
        overflow: lines == null ? null : TextOverflow.ellipsis,
        style: WorkerLook.small.copyWith(color: WorkerLook.ink, fontSize: 13))),
    ]),
  );
}

class WorkerServiceHeading extends StatelessWidget {
  const WorkerServiceHeading({
    super.key, required this.title, required this.reference,
    this.image, this.variant, this.badge,
  });
  final String title;
  final String reference;
  final String? image;
  final String? variant;
  final Widget? badge;

  @override
  Widget build(BuildContext context) {
    const fallback = WorkerIcon(Icons.home_repair_service_outlined, size: 46);
    return Row(children: [
      if (image?.trim().isNotEmpty == true)
        ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Image.network(image!, width: 46, height: 46, fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => fallback),
        )
      else
        fallback,
      const SizedBox(width: 11),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: WorkerLook.title),
        if (variant?.trim().isNotEmpty == true) Text(variant!, style: WorkerLook.small),
        Text(reference, style: WorkerLook.small),
      ])),
      if (badge != null) ...[
        const SizedBox(width: 6),
        ConstrainedBox(constraints: const BoxConstraints(maxWidth: 100), child: badge),
      ],
    ]);
  }
}

class WorkerAmounts extends StatelessWidget {
  const WorkerAmounts(this.label, this.value, {super.key});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Row(children: [
    Expanded(flex: 3, child: Text(label, style: WorkerLook.small)),
    const SizedBox(width: 10),
    Flexible(flex: 2, child: Align(
      alignment: Alignment.centerRight,
      child: Text(value, textAlign: TextAlign.end, style: WorkerLook.title),
    )),
  ]);
}

class WorkerWeek extends StatelessWidget {
  const WorkerWeek({
    super.key, required this.hours, required this.onToggle,
    required this.onTime, required this.format, this.saving = false,
  });

  final Map<int, Map<String, String>> hours;
  final void Function(int, bool) onToggle;
  final void Function(int, String) onTime;
  final String Function(String) format;
  final bool saving;

  static String weekday(int day) => AirwayText.tr(
    const ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'][day],
    const ['सोमवार', 'मंगलवार', 'बुधवार', 'गुरुवार', 'शुक्रवार', 'शनिवार', 'रविवार'][day],
  );

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    return Column(children: List.generate(7, (day) {
      final slot = hours[day];
      final selected = slot != null;
      return Card(
        child: Column(children: [
          SwitchListTile.adaptive(
            value: selected, title: Text(weekday(day), style: WorkerLook.title),
            activeTrackColor: WorkerLook.green,
            onChanged: saving ? null : (value) => onToggle(day, value),
          ),
          if (selected)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
              child: Row(children: [
                for (final key in ['start', 'end']) ...[
                  if (key == 'end') const SizedBox(width: 10),
                  Expanded(child: OutlinedButton(
                    onPressed: saving ? null : () => onTime(day, key),
                    child: Column(children: [
                      Text(key == 'start' ? t('From', 'से') : t('To', 'तक'), style: WorkerLook.small),
                      Text(format(slot[key]!), textAlign: TextAlign.center, style: WorkerLook.title),
                    ]),
                  )),
                ],
              ]),
            ),
        ]),
      );
    }));
  }
}
