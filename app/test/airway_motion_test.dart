import 'package:airway/core/widgets/airway_motion.dart';
import 'package:airway/features/worker/presentation/worker_agenda.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lottie/lottie.dart';

void main() {
  testWidgets('payment asset plays once and matching stops, with a reduced motion fallback', (tester) async {
    final composition = await AssetLottie('assets/animations/payment_check.json').load();
    expect(composition.layers, hasLength(2));
    expect(composition.duration.inMilliseconds, lessThan(1000));
    for (final reduced in [true, false]) {
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: MediaQuery(
        data: MediaQueryData(disableAnimations: reduced),
        child: const Column(children: [PaymentCheck(), MatchingIcon()]),
      ))));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.check_circle_rounded), reduced ? findsOneWidget : findsNothing);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('week can change days with large text and narrow screens', (tester) async {
    final date = DateTime(2026, 12, 31);
    DateTime? day;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: MediaQuery(
      data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
      child: SizedBox(width: 300, child: WorkerAgenda(
        week: List.generate(7, (i) => date.add(Duration(days: i))),
        selected: date, starts: [date], schedules: const [], onDay: (next) => day = next,
      )),
    ))));
    await tester.tap(find.text('1'));
    expect(day, DateTime(2027, 1, 1));
    expect(tester.takeException(), isNull);
  });
}
