import 'package:flutter/material.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'worker_money.dart';
import 'worker_ui.dart';

class WorkerGoals extends StatelessWidget {
  const WorkerGoals(this.data, {super.key, this.onOpen});
  final Map<String, dynamic> data;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final count = int.tryParse('${data['monthly_eligible_jobs_count']}') ?? 0;
    int target(Map row) => int.tryParse('${row['jobs']}') ?? 0;
    final goals = (data['milestones'] as List? ?? const []).whereType<Map>()
        .where((r) => target(r) > 0).toList()..sort((a, b) => target(a).compareTo(target(b)));
    if (goals.isEmpty) return const SizedBox.shrink();
    final next = goals.where((r) => target(r) > count).firstOrNull;
    final limit = target(next ?? goals.last);
    final remaining = limit - count;
    final reward = workerMoney(workerPaise(next?['reward']));
    final balance = workerMoney(workerPaise(data['balance']));
    final compact = onOpen != null;
    final title = next == null ? t('All monthly goals reached', 'इस महीने के सभी लक्ष्य पूरे')
        : t('$remaining more ${remaining == 1 ? "job" : "jobs"} for $reward', '$reward के लिए $remaining काम और');
    return Material(
      color: WorkerLook.rewardSurface,
      shape: const RoundedRectangleBorder(borderRadius: WorkerLook.corners, side: BorderSide(color: WorkerLook.rewardLine)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(onTap: onOpen, child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            const Icon(Icons.emoji_events_rounded, color: WorkerLook.reward, size: 21),
            const SizedBox(width: 7),
            Expanded(child: Text(t('Monthly rewards', 'मासिक रिवॉर्ड'), style: WorkerLook.title.copyWith(color: WorkerLook.reward))),
            if (compact) const Icon(Icons.arrow_forward_rounded, color: WorkerLook.reward, size: 18),
          ]),
          const SizedBox(height: 8),
          Text(title, style: WorkerLook.heading),
          const SizedBox(height: 10),
          WorkerProgress(count / limit, color: WorkerLook.rewardAccent, track: WorkerLook.rewardLine,
              label: t('$count eligible jobs', '$count योग्य काम')),
          const SizedBox(height: 6),
          Wrap(alignment: WrapAlignment.spaceBetween, spacing: 8, children: [
            Text(next == null ? t('$count eligible jobs', '$count योग्य काम') : t('$count of $limit eligible jobs', '$limit में से $count योग्य काम'), style: WorkerLook.small),
            if (compact) Text(t('$balance in rewards', 'रिवॉर्ड बैलेंस $balance'), style: WorkerLook.title),
          ]),
          if (!compact) ...[
            const Divider(height: 24),
            for (final goal in goals)
              Padding(padding: const EdgeInsets.only(bottom: 10), child: Row(children: [
                Icon(goal['achieved'] == true ? Icons.check_circle_rounded :
                    goal == next ? Icons.flag_rounded : Icons.circle_outlined, size: 17,
                    color: goal['achieved'] == true ? WorkerLook.green : goal == next ? WorkerLook.reward : WorkerLook.muted),
                const SizedBox(width: 8),
                Expanded(child: Text(t('${target(goal)} jobs', '${target(goal)} काम'), style: WorkerLook.title)),
                Flexible(child: Text(workerMoney(workerPaise(goal['reward'])), style: WorkerLook.heading)),
              ])),
            Text(t('Complete jobs worth more than ₹500 before discounts and tax. Confirm completion by OTP. Cancelled jobs, refunds and open disputes don’t count.',
              'छूट और टैक्स से पहले ₹500 से ज़्यादा के काम OTP से पूरे करें। रद्द, रिफ़ंड और खुले विवाद वाले काम नहीं गिने जाते।'), style: WorkerLook.small),
            const SizedBox(height: 5),
            Text(t('Goals reset each month. Earned rewards stay in your balance until you transfer them.',
              'हर महीने नए लक्ष्य मिलते हैं। कमाए रिवॉर्ड ट्रांसफ़र तक बैलेंस में रहते हैं।'), style: WorkerLook.small),
          ] else
            Text(t('See eligible jobs and all rewards', 'पात्रता और सभी रिवॉर्ड देखें'), style: WorkerLook.small.copyWith(color: WorkerLook.reward)),
        ]),
      )),
    );
  }
}
