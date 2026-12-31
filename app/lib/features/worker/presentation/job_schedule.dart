import 'dart:async';

import 'package:airway/core/localization/airway_text.dart';
import 'package:flutter/material.dart';

import 'worker_ui.dart';

typedef JobRow = Map<String, dynamic>;

DateTime? jobStart(JobRow job) =>
    DateTime.tryParse(job['scheduled_at']?.toString() ?? '')?.toLocal();

bool isClosedJob(JobRow job) => const {
  'completed',
  'cancelled',
  'expired',
  'rejected',
}.contains(job['status']);

bool isWorking(JobRow job) =>
    job['status'] == 'in_progress' ||
    (job['arrived_at'] != null &&
        const {'assigned', 'confirmed'}.contains(job['status']));

bool awaitingVisit(JobRow job) =>
    !isWorking(job) && const {'assigned', 'confirmed'}.contains(job['status']);

/// Keep current work accessible. Older unresolved visits follow upcoming slots.
List<JobRow> activeJobs(Iterable<JobRow> jobs, DateTime now) {
  int rank(JobRow job) {
    if (isWorking(job)) return 0;
    final start = jobStart(job);
    if (start == null || start.isBefore(DateUtils.dateOnly(now))) return 2;
    return 1;
  }

  int time(JobRow job) =>
      jobStart(job)?.millisecondsSinceEpoch ?? 8640000000000000;
  return jobs.where((job) => !isClosedJob(job)).toList()..sort((a, b) {
    final group = rank(a).compareTo(rank(b));
    if (group != 0) return group;
    final byTime = time(a).compareTo(time(b));
    return byTime != 0 ? byTime : '${a['id']}'.compareTo('${b['id']}');
  });
}

String timeUntilVisit(DateTime start, DateTime now) {
  final t = AirwayText.tr;
  final remaining = start.difference(now);
  if (remaining <= Duration.zero) {
    return t('Scheduled time reached', 'काम का समय हो गया');
  }
  // Round up so a visit never shows zero minutes before it starts.
  final minutes = (remaining.inMicroseconds / Duration.microsecondsPerMinute)
      .ceil();
  final days = minutes ~/ 1440;
  final hours = minutes ~/ 60 % 24;
  final mins = minutes % 60;
  final parts = [
    if (days > 0) t(days == 1 ? '1 day' : '$days days', '$days दिन'),
    if (hours > 0) t(hours == 1 ? '1 hr' : '$hours hrs', '$hours घंटे'),
    if (mins > 0) t('$mins min', '$mins मिनट'),
  ].join(' ');
  return t('$parts left', '$parts बाकी');
}

/// A single clock for every visible job. Re-align after sleep or a clock change.
class JobMinuteClock extends ValueNotifier<DateTime> {
  JobMinuteClock() : super(DateTime.now());
  Timer? _timer;

  void resume() {
    pause();
    final now = DateTime.now();
    value = now;
    final next = DateTime.fromMillisecondsSinceEpoch(
      (now.millisecondsSinceEpoch ~/ 60000 + 1) * 60000,
    );
    _timer = Timer(next.difference(now), resume);
  }

  void pause() => _timer?.cancel();

  @override
  void dispose() {
    pause();
    super.dispose();
  }
}

class VisitCountdown extends StatelessWidget {
  const VisitCountdown(this.start, this.clock, {super.key});
  final DateTime start;
  final JobMinuteClock clock;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<DateTime>(
    valueListenable: clock,
    builder: (context, now, _) => DecoratedBox(
      decoration: BoxDecoration(
        color: WorkerLook.soft,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.timer_outlined,
              color: WorkerLook.forest,
              size: 18,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                timeUntilVisit(start, now),
                style: WorkerLook.title.copyWith(
                  color: WorkerLook.forest,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
