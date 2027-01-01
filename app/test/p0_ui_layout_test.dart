import 'package:airway/core/theme/airway_theme.dart';
import 'package:airway/core/widgets/customer_ui.dart';
import 'package:airway/features/worker/presentation/worker_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('customer payment CTA retains its callback and touch target', (tester) async {
    var reviews = 0;
    await tester.pumpWidget(MaterialApp(
      theme: AirwayTheme.light,
      home: Scaffold(
        body: Center(
          child: FilledButton(
            style: CustomerUi.primary,
            onPressed: () => reviews++,
            child: const Text('Review & pay'),
          ),
        ),
      ),
    ));
    final button = find.byType(FilledButton);
    expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
    await tester.tap(button);
    expect(reviews, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('worker actions remain reachable with large text on a small phone', (tester) async {
    var accepts = 0;
    var declines = 0;
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      theme: AirwayTheme.light,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.4)),
        child: child!,
      ),
      home: WorkerPage(body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          WorkerActions(
            primary: FilledButton(
              onPressed: () => accepts++,
              child: const Text('Accept request'),
            ),
            secondary: OutlinedButton(
              onPressed: () => declines++,
              child: const Text('Decline'),
            ),
          ),
        ],
      )),
    ));
    final accept = find.byType(FilledButton);
    final decline = find.byType(OutlinedButton);
    expect(tester.getSize(accept).height, greaterThanOrEqualTo(48));
    expect(tester.getSize(decline).height, greaterThanOrEqualTo(48));
    expect(tester.getTopLeft(accept).dy, lessThan(tester.getTopLeft(decline).dy));
    await tester.tap(accept);
    await tester.tap(decline);
    expect(accepts, 1);
    expect(declines, 1);
    expect(tester.takeException(), isNull);
  });
}
