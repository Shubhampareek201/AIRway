import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/widgets/airway_motion.dart';

import '../data/worker_models.dart';
import 'worker_money.dart';
import 'worker_ui.dart';

class OfferDistance extends StatelessWidget {
  const OfferDistance(this.offer, {super.key});
  final WorkerOffer offer;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final metres = offer.distanceMeters;
    final limit = offer.baseDistanceKm;
    if (metres == null && limit == null) return const SizedBox.shrink();
    final distance = metres == null
        ? '≤ $limit'
        : (metres / 1000)
              .toStringAsFixed(3)
              .replaceFirst(RegExp(r'\.?0+$'), '');
    return Wrap(
      spacing: 8,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          '$distance KM',
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w900,
            color: Colors.black,
          ),
        ),
        Text(
          t('Straight line from work pin', 'काम के पिन से सीधी दूरी'),
          style: WorkerLook.small,
        ),
      ],
    );
  }
}

/// A prospective job count, never a credit on acceptance.
class OfferHighlights extends StatelessWidget {
  const OfferHighlights(this.offer, {super.key, this.animate = false});
  final WorkerOffer offer;
  final bool animate;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final payout = offer.workerPayout;
    final jobs = offer.eligibleRewardJobs;
    final name = offer.customerName?.trim();
    final reput = offer.customerReputation;
    final rating = (reput['customer_rating_count'] as num? ?? 0) > 0
        ? "  ·  ★ ${reput['customer_rating_average']} (${reput['customer_rating_count']})"
        : '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            color: WorkerLook.soft,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(13, 11, 13, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                JobPay(
                  payout?.toStringAsFixed(2),
                  label: offer.currentStatus == WorkerOffer.pending
                      ? t('Estimated service earnings', 'सेवा की अनुमानित कमाई')
                      : t('Service earnings', 'सेवा की कमाई'),
                  rewards: offer.currentStatus == WorkerOffer.pending
                      ? jobs
                      : 0,
                  animate: animate,
                  key: ValueKey(offer.alertKey),
                ),
                OfferDistance(offer),
              ],
            ),
          ),
        ),
        if (name?.isNotEmpty == true || rating.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 7),
            child: WorkerInfo(
              Icons.person_outline_rounded,
              "${name?.isNotEmpty == true ? name : t('Customer', 'ग्राहक')}$rating",
            ),
          ),
      ],
    );
  }
}

class JobPay extends StatelessWidget {
  const JobPay(
    this.amount, {
    super.key,
    this.label,
    this.rewards = 0,
    this.animate = true,
  });

  final Object? amount;
  final String? label;
  final int rewards;
  final bool animate;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final paise = workerPaise(amount);
    if (paise == null) {
      return Text(t('Service pay unavailable', 'कमाई अभी उपलब्ध नहीं है'), style: WorkerLook.small);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 9,
          children: [
            Text(
              workerMoney(paise),
              style: WorkerLook.heading.copyWith(
                color: Colors.black,
                fontSize: 25,
                fontWeight: FontWeight.w900,
              ),
            ),
            Text(label ?? t('Service earnings', 'सेवा की कमाई'), style: WorkerLook.small),
          ],
        ),
        if (rewards > 0)
          Container(
            margin: const EdgeInsets.only(top: 7),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            decoration: BoxDecoration(
              color: WorkerLook.rewardSurface,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                _RewardStar(animate: animate),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    t(
                      '+$rewards toward monthly rewards after verified completion',
                      'काम पूरा होने की पुष्टि पर मासिक इनाम के लिए +$rewards',
                    ),
                    style: WorkerLook.small.copyWith(
                      color: WorkerLook.reward,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _RewardStar extends StatelessWidget {
  const _RewardStar({required this.animate});
  final bool animate;

  @override
  Widget build(BuildContext context) {
    const trophy = Icon(
      Icons.emoji_events_rounded,
      size: 23,
      color: WorkerLook.rewardAccent,
    );
    if (!animate || AirMotion.reduced(context)) return trophy;
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: TweenAnimationBuilder<double>(
          duration: const Duration(milliseconds: 820),
          tween: Tween(begin: 0, end: 1),
          child: trophy,
          builder: (_, v, child) {
            final pop = math.sin(v * math.pi);
            return SizedBox.square(
              dimension: 29,
              child: Stack(
                alignment: Alignment.center,
                clipBehavior: Clip.none,
                children: [
                  Transform.scale(scale: .8 + .2 * v + .32 * pop, child: child),
                  for (final side in [-1, 1])
                    Transform.translate(
                      offset: Offset(side * (8 + 9 * v), -14 * pop),
                      child: Opacity(
                        opacity: pop.clamp(0.0, 1.0),
                        child: const Icon(
                          Icons.auto_awesome,
                          size: 11,
                          color: WorkerLook.reward,
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
