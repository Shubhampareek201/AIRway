import 'package:flutter/material.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'worker_ui.dart';

class WorkerAgenda extends StatelessWidget {
  const WorkerAgenda({super.key, required this.week, required this.selected,
    required this.starts, required this.schedules, required this.onDay});
  final List<DateTime> week, starts;
  final DateTime selected;
  final List<Map<String, dynamic>> schedules;
  final ValueChanged<DateTime> onDay;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final day = selected.weekday - 1;
    final hours = schedules.where((s) => s['is_active'] == true &&
        int.tryParse('${s['weekday']}') == day).map((s) =>
          '${_short(s['start_time'])}–${_short(s['end_time'])}').join(' · ');
    return Card(margin: const EdgeInsets.only(bottom: 8), child: Padding(
      padding: const EdgeInsets.all(10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        LayoutBuilder(builder: (context, box) {
          final width = ((box.maxWidth - 24) / 7).clamp(
              MediaQuery.textScalerOf(context).scale(12) > 15 ? 64.0 : 44.0, 104.0).toDouble();
          return SingleChildScrollView(
            key: const PageStorageKey('worker-week-days'), scrollDirection: Axis.horizontal,
            child: Row(children: [
              for (final date in week) _day(context, date, width),
            ]),
          );
        }),
        const SizedBox(height: 9),
        Text([MaterialLocalizations.of(context).formatMediumDate(selected),
          if (hours.isNotEmpty) t('Usual hours $hours', 'सामान्य समय $hours')].join(' · '), style: WorkerLook.small),
      ]),
    ));
  }

  String _short(dynamic value) => (value?.toString() ?? '').split(':').take(2).join(':');

  Widget _day(BuildContext context, DateTime date, double width) {
    final t = AirwayText.tr;
    final current = DateUtils.isSameDay(date, selected);
    final count = starts.where((start) => DateUtils.isSameDay(date, start)).length;
    final day = date.weekday - 1;
    final name = t(const ['Mon','Tue','Wed','Thu','Fri','Sat','Sun'][day],
        const ['सोम','मंगल','बुध','गुरु','शुक्र','शनि','रवि'][day]);
    return Semantics(button: true, selected: current, excludeSemantics: true,
      label: '${MaterialLocalizations.of(context).formatFullDate(date)} · ${t("$count visits", "$count काम")}',
      onTap: () => onDay(date),
      child: InkWell(onTap: () => onDay(date), borderRadius: BorderRadius.circular(12),
        child: AnimatedContainer(duration: WorkerLook.motion(context), width: width,
          padding: const EdgeInsets.symmetric(vertical: 7), margin: EdgeInsets.only(right: date == week.last ? 0 : 4),
          decoration: BoxDecoration(color: current ? WorkerLook.forest : WorkerLook.paper, borderRadius: BorderRadius.circular(12)),
          child: Column(children: [
            Text(name, style: WorkerLook.small.copyWith(color: current ? Colors.white : WorkerLook.muted)),
            Text('${date.day}', style: WorkerLook.heading.copyWith(color: current ? Colors.white : WorkerLook.ink)),
            const SizedBox(height: 4),
            CircleAvatar(radius: 3, backgroundColor: count == 0 ? Colors.transparent :
                current ? const Color(0xFFFFDA8A) : WorkerLook.green),
          ]),
        )),
    );
  }
}
