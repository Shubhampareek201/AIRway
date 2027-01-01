import 'dart:async';
import 'package:flutter/material.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/theme/airway_colors.dart';

abstract final class WorkerLook {
  static const forest = Color(0xFF214735);
  static const green = AirwayColors.primary;
  static const ink = AirwayColors.text;
  static const muted = Color(0xFF5F6A64);
  static const paper = Color(0xFFF6F8F7);
  static const soft = AirwayColors.primarySoft;
  static const line = Color(0xFFE3E9E5);
  static const page = TextStyle(fontSize: 19, fontWeight: FontWeight.w800, letterSpacing: -.4, color: ink);
  static Duration motion(BuildContext context, [int ms = 180]) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : Duration(milliseconds: ms);
  static bool narrow(BuildContext context, double width) =>
      width < 310 || MediaQuery.textScalerOf(context).scale(13) > 16;
  static const amber = Color(0xFF915919);
  static const reward = Color(0xFF5838A8);
  static const rewardAccent = Color(0xFF7652D6);
  static const rewardSurface = Color(0xFFF3F0FF);
  static const rewardLine = Color(0xFFDED6FA);
  static const heading = TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: ink, letterSpacing: -.2);
  static const title = TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: ink, height: 1.3);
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
          backgroundColor: Colors.white,
          foregroundColor: WorkerLook.ink,
          surfaceTintColor: Colors.transparent,
          elevation: 0, scrolledUnderElevation: 0,
          titleTextStyle: WorkerLook.page,
          centerTitle: false,
        ),
        cardTheme: base.cardTheme.copyWith(
          color: Colors.white, elevation: 0, surfaceTintColor: Colors.transparent,
          shape: WorkerLook.outline, margin: const EdgeInsets.only(bottom: 8),
        ),
        listTileTheme: base.listTileTheme.copyWith(
          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
          iconColor: WorkerLook.green, horizontalTitleGap: 12, minLeadingWidth: 24,
          titleTextStyle: WorkerLook.title, subtitleTextStyle: WorkerLook.small,
        ),
        expansionTileTheme: base.expansionTileTheme.copyWith(
          shape: const Border(), collapsedShape: const Border(),
          tilePadding: const EdgeInsets.symmetric(horizontal: 14),
          iconColor: WorkerLook.green, textColor: WorkerLook.green,
        ),
        navigationBarTheme: base.navigationBarTheme.copyWith(
          height: 62, elevation: 0, backgroundColor: Colors.white,
          surfaceTintColor: Colors.transparent, indicatorColor: WorkerLook.soft,
          labelTextStyle: WidgetStateProperty.resolveWith<TextStyle>((states) {
            final active = states.contains(WidgetState.selected);
            return TextStyle(fontSize: 11, color: active ? WorkerLook.green : WorkerLook.muted,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500);
          }),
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
          minimumSize: const Size(48, 48), padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          backgroundColor: WorkerLook.green, foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
        )),
        outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(
          minimumSize: const Size(48, 48), padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          foregroundColor: WorkerLook.green, side: const BorderSide(color: AirwayColors.borderStrong),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        )),
        chipTheme: base.chipTheme.copyWith(
          backgroundColor: Colors.white, selectedColor: WorkerLook.soft,
          side: const BorderSide(color: WorkerLook.line),
          shape: const StadiumBorder(),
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
    const fallback = WorkerIcon(Icons.home_repair_service_outlined, size: 44);
    return LayoutBuilder(builder: (context, bounds) {
      final compact = WorkerLook.narrow(context, bounds.maxWidth) || bounds.maxWidth < 365;
      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (image?.trim().isNotEmpty == true)
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Image.network(image!, width: 44, height: 44, fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => fallback),
          )
        else
          fallback,
        const SizedBox(width: 11),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: WorkerLook.heading),
          if (variant?.trim().isNotEmpty == true) Text(variant!, style: WorkerLook.small),
          Text(reference, style: WorkerLook.small),
          if (compact && badge != null) ...[const SizedBox(height: 6), badge!],
        ])),
        if (!compact && badge != null) ...[
          const SizedBox(width: 8),
          ConstrainedBox(constraints: BoxConstraints(maxWidth: bounds.maxWidth * .37), child: badge),
        ],
      ]);
    });
  }
}

/// Use the same authenticated image for the preview and the zoomed view.
class WorkerPhoto extends StatelessWidget {
  const WorkerPhoto(this.url, {super.key, required this.headers, this.height = 150, this.width = double.infinity});

  final String url;
  final Future<Map<String, String>> headers;
  final double height;
  final double width;

  void _open(BuildContext context, ImageProvider image) {
    showDialog<void>(
      context: context,
      builder: (dialog) => Dialog.fullscreen(
        backgroundColor: Colors.black,
        child: SafeArea(child: Stack(fit: StackFit.expand, children: [
          InteractiveViewer(
            maxScale: 5,
            child: Image(image: image, fit: BoxFit.contain,
                errorBuilder: (_, _, _) => const Center(child: Icon(Icons.broken_image_outlined, color: Colors.white))),
          ),
          Positioned(top: 8, right: 8, child: IconButton(
            style: IconButton.styleFrom(backgroundColor: Colors.black54, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(dialog),
            tooltip: AirwayText.tr('Close photo', 'फ़ोटो बंद करें'),
            icon: const Icon(Icons.close_rounded),
          )),
        ])),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final unavailable = Center(child: Icon(Icons.broken_image_outlined, color: WorkerLook.muted,
        semanticLabel: t('Photo unavailable', 'फ़ोटो उपलब्ध नहीं है')));
    return SizedBox(width: width, height: height, child: ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: ColoredBox(color: WorkerLook.paper, child: FutureBuilder<Map<String, String>>(
        future: headers,
        builder: (context, snapshot) {
          if (snapshot.hasError || url.isEmpty) return unavailable;
          if (!snapshot.hasData) return const Center(child: CircularProgressIndicator(strokeWidth: 2));
          final image = NetworkImage(url, headers: snapshot.data);
          return Semantics(
            button: true, label: t('Open photo and zoom', 'फ़ोटो खोलें और ज़ूम करें'),
            child: InkWell(
              onTap: () => _open(context, image),
              child: Stack(fit: StackFit.expand, children: [
                Image(image: image, fit: BoxFit.cover, errorBuilder: (_, _, _) => unavailable),
                const Positioned(bottom: 8, right: 8, child: CircleAvatar(
                  radius: 15, backgroundColor: Colors.black54, child: Icon(Icons.zoom_in, color: Colors.white, size: 19),
                )),
              ]),
            ),
          );
        },
      )),
    ));
  }
}

class WorkerAmounts extends StatelessWidget {
  const WorkerAmounts(this.label, this.value, {super.key});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, bounds) {
    final stack = WorkerLook.narrow(context, bounds.maxWidth) || value.length > 15;
    return Flex(
      direction: stack ? Axis.vertical : Axis.horizontal,
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: stack ? CrossAxisAlignment.start : CrossAxisAlignment.center,
      children: [
        if (stack) Text(label, style: WorkerLook.small)
        else Expanded(child: Text(label, style: WorkerLook.small)),
        SizedBox(width: stack ? 0 : 10, height: stack ? 3 : 0),
        Text(value, style: WorkerLook.title),
      ],
    );
  });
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
          if (selected && slot['start']!.compareTo(slot['end']!) >= 0)
            Padding(padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                child: Text(t('End time must be after start time.', 'समाप्ति समय शुरू होने के बाद होना चाहिए।'),
                    style: WorkerLook.small.copyWith(color: AirwayColors.error))),
          AnimatedSize(
            duration: WorkerLook.motion(context),
            alignment: Alignment.topCenter,
            child: !selected ? const SizedBox(width: double.infinity) : Padding(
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
          ),
        ]),
      );
    }));
  }
}

/// A single set of chips for jobs, requests, payouts and service selection.
class WorkerFilters extends StatelessWidget {
  const WorkerFilters({super.key, required this.labels, required this.selected,
    required this.onChange, this.enabled});
  final List<String> labels;
  final int selected;
  final ValueChanged<int> onChange;
  final bool Function(int)? enabled;

  @override
  Widget build(BuildContext context) => Wrap(spacing: 7, runSpacing: 2, children: [
    for (var i = 0; i < labels.length; i++)
      ChoiceChip(
        label: Text(labels[i]), selected: i == selected, showCheckmark: false,
        labelStyle: TextStyle(fontSize: 12, fontWeight: FontWeight.w600,
            color: i == selected ? Colors.white :
                enabled?.call(i) == false ? WorkerLook.muted : WorkerLook.green),
        labelPadding: const EdgeInsets.symmetric(horizontal: 4),
        backgroundColor: Colors.white, selectedColor: WorkerLook.green,
        side: BorderSide(color: i == selected ? WorkerLook.green : WorkerLook.line),
        onSelected: enabled?.call(i) == false ? null : (_) => onChange(i),
      ),
  ]);
}

class WorkerProgress extends StatelessWidget {
  const WorkerProgress(this.value, {super.key, this.label,
    this.color = WorkerLook.green, this.track = WorkerLook.line});
  final Color color, track;
  final double value;
  final String? label;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween<double>(end: value.clamp(0.0, 1.0).toDouble()),
    duration: WorkerLook.motion(context, 260), curve: Curves.easeOutCubic,
    builder: (_, progress, _) => LinearProgressIndicator(
      value: progress, semanticsLabel: label, minHeight: 5,
      borderRadius: BorderRadius.circular(8),
      color: color, backgroundColor: track,
    ),
  );
}

class WorkerActions extends StatelessWidget {
  const WorkerActions({super.key, this.secondary, required this.primary});
  final Widget? secondary;
  final Widget primary;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, bounds) {
    if (secondary == null) return SizedBox(width: double.infinity, child: primary);
    if (WorkerLook.narrow(context, bounds.maxWidth)) {
      return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [primary, const SizedBox(height: 6), secondary!]);
    }
    return Row(children: [
      Expanded(flex: 2, child: secondary!), const SizedBox(width: 10),
      Expanded(flex: 3, child: primary),
    ]);
  });
}

class WorkerRetry extends StatelessWidget {
  const WorkerRetry({super.key, required this.onRetry, required this.title});
  final VoidCallback onRetry;
  final String title;

  @override
  Widget build(BuildContext context) => Center(child: SingleChildScrollView(
    padding: const EdgeInsets.all(24),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      const WorkerIcon(Icons.cloud_off_outlined, size: 52),
      const SizedBox(height: 12),
      Text(title, textAlign: TextAlign.center, style: WorkerLook.heading),
      const SizedBox(height: 16),
      FilledButton.icon(onPressed: onRetry, icon: const Icon(Icons.refresh_rounded, size: 18),
          label: Text(AirwayText.tr('Retry', 'फिर कोशिश करें'))),
    ]),
  ));
}

/// Block accidental route exits while edits are pending. Successful saves still
/// pop explicitly with their original result.
class WorkerEditGuard extends StatelessWidget {
  const WorkerEditGuard({super.key, required this.saving, required this.dirty, required this.child});
  final bool saving;
  final bool dirty;
  final Widget child;

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !saving && !dirty,
    onPopInvokedWithResult: (popped, _) async {
      if (popped || saving || !dirty || ModalRoute.of(context)?.isCurrent != true) return;
      final t = AirwayText.tr;
      final discard = await showDialog<bool>(
        context: context, builder: (dialog) => AlertDialog(
          scrollable: true, title: Text(t('Discard changes?', 'बदलाव हटाएँ?')),
          content: Text(t('You have unsaved changes.', 'आपके बदलाव अभी सेव नहीं हुए हैं।')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog, false),
                child: Text(t('Keep editing', 'बदलते रहें'))),
            FilledButton(onPressed: () => Navigator.pop(dialog, true),
                child: Text(t('Discard', 'बदलाव हटाएँ'))),
          ],
        ),
      );
      if (discard == true && context.mounted) Navigator.pop(context);
    },
    child: child,
  );
}

/// Repaint only the countdown. Parents regroup offers at their actual deadline.
class WorkerOfferClock extends StatefulWidget {
  const WorkerOfferClock({super.key, required this.deadline});
  final DateTime deadline;

  @override
  State<WorkerOfferClock> createState() => _WorkerOfferClockState();
}

class _WorkerOfferClockState extends State<WorkerOfferClock> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void didUpdateWidget(WorkerOfferClock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.deadline != widget.deadline) _start();
  }

  void _start() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      final expired = !widget.deadline.isAfter(DateTime.now());
      if (expired) timer.cancel();
      if (mounted && (expired || WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed)) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final seconds = (widget.deadline.difference(DateTime.now()).inMilliseconds / 1000).ceil();
    final t = AirwayText.tr;
    if (seconds <= 0) return WorkerTag(t('Expired', 'समय समाप्त'), color: WorkerLook.muted);
    final clock = [if (seconds >= 3600) seconds ~/ 3600, seconds ~/ 60 % 60, seconds % 60]
        .map((n) => n.toString().padLeft(2, '0')).join(':');
    return Padding(padding: const EdgeInsets.symmetric(vertical: 4),
      child: WorkerTag(t('$clock left', '$clock बाकी'), icon: Icons.timer_outlined,
          color: seconds <= 60 ? WorkerLook.amber : WorkerLook.green));
  }
}
