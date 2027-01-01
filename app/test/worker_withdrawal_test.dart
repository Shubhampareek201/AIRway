import 'package:airway/core/localization/airway_locale.dart';
import 'package:airway/features/worker/data/worker_models.dart';
import 'package:airway/features/worker/presentation/widgets/worker_payout_account.dart';
import 'package:airway/features/worker/presentation/worker_money.dart';
import 'package:airway/features/worker/presentation/worker_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _bank = WorkerBank(
  name: 'Demo Bank',
  holder: 'Example Worker',
  ifsc: 'DEMO0000001',
  last4: '0012',
  demo: true,
  version: 'test',
);

Future<void> openSheet(
  WidgetTester tester,
  ValueChanged<int?> result, {
  bool rewards = false,
  bool largeText = false,
}) async {
  await tester.binding.setSurfaceSize(const Size(335, 690));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(largeText ? 1.6 : 1)),
        child: child!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async => result(
              await reviewBankPayout(
                context,
                _bank,
                rewards ? 15025 : 120000,
                minimumBalance: rewards ? null : 50000,
                rewards: rewards,
              ),
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    ),
  );
  await tap(tester, 'Open');
}

Future<void> tap(WidgetTester tester, String label) async {
  final button = find.text(label);
  await tester.ensureVisible(button);
  await tester.pumpAndSettle();
  await tester.tap(button);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'choose part of earnings, review the remainder, edit and confirm',
    (tester) async {
      final results = <int?>[];
      await openSheet(tester, results.add);
      expect(find.text('₹1,200'), findsOneWidget);
      final input = find.byType(TextField);
      expect(tester.widget<TextField>(input).controller!.text, isEmpty);
      for (final bad in [
        '0',
        '-1',
        'NaN',
        '1200.01',
        '2.333',
        '184467440737095517',
      ]) {
        await tester.enterText(input, bad);
        await tester.pumpAndSettle();
        expect(
          tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNull,
        );
      }
      await tester.enterText(input, '900');
      await tester.pumpAndSettle();
      expect(find.text('₹300'), findsOneWidget);
      expect(find.textContaining('unlocks at ₹500'), findsOneWidget);
      await tap(tester, 'Review transfer');
      expect(find.text('₹900'), findsOneWidget);
      expect(find.text('Demo Bank · •••• 0012'), findsOneWidget);
      expect(results, isEmpty);
      await tap(tester, 'Edit amount');
      await tester.enterText(input, '100.05');
      await tester.pumpAndSettle();
      expect(find.text('₹1,099.95'), findsOneWidget);
      await tap(tester, 'Review transfer');
      await tap(tester, 'Transfer ₹100.05 · Demo');
      expect(results, [10005]);
      expect(transferAmount(results.single!), '100.05');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('full transfer stays optional and requires confirmation', (
    tester,
  ) async {
    final results = <int?>[];
    await openSheet(tester, results.add);
    await tap(tester, 'Use full balance');
    expect(find.text('₹0'), findsOneWidget);
    expect(results, isEmpty);
    await tap(tester, 'Review transfer');
    await tap(tester, 'Transfer ₹1,200 · Demo');
    expect(results, [120000]);
  });

  testWidgets(
    'reward transfers support paise below the job balance threshold',
    (tester) async {
      final results = <int?>[];
      await openSheet(tester, results.add, rewards: true);
      await tester.enterText(find.byType(TextField), '0.01');
      await tester.pumpAndSettle();
      expect(find.text('₹150.24'), findsOneWidget);
      expect(find.textContaining('₹500'), findsNothing);
      await tap(tester, 'Review transfer');
      expect(find.text('Review reward payout'), findsOneWidget);
      expect(
        tester.widget<Text>(find.text('₹0.01')).style?.color,
        WorkerLook.reward,
      );
      await tap(tester, 'Transfer ₹0.01 · Demo');
      expect(results, [1]);
    },
  );

  testWidgets('Hindi review fits a narrow phone and cancelling posts nothing', (
    tester,
  ) async {
    AirwayLocale.notifier.value = const Locale('hi');
    addTearDown(() => AirwayLocale.notifier.value = const Locale('en'));
    final results = <int?>[];
    await openSheet(tester, results.add, largeText: true);
    await tester.enterText(find.byType(TextField), '1145.25');
    await tester.pumpAndSettle();
    await tap(tester, 'राशि जाँचें');
    expect(find.text('₹54.75'), findsOneWidget);
    await tap(tester, 'राशि बदलें');
    await tap(tester, 'रद्द करें');
    expect(results, [null]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'earning history separates previous transfers, pending money and wallet remainder',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: WorkerPaySplit({
              'status': 'reserved',
              'partial_paid_amount': '100.00',
              'net_amount': '1100.00',
              'reservation_remainder': '750.00',
            }),
          ),
        ),
      );
      for (final label in ['₹100', '₹350', '₹750']) {
        expect(find.text(label), findsOneWidget);
      }
      expect(find.text('₹1,100'), findsNothing);
    },
  );
}
