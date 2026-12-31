import 'package:airway/features/worker/presentation/widgets/extra_service_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('payment for a separate service must settle before completion', () {
    expect(
      extraWorkHold([
        {'status': 'pending_customer'},
      ]),
      isNotNull,
    );
    expect(
      extraWorkHold([
        {
          'status': 'approved',
          'payment_choice': 'separate',
          'payment_status': 'pending',
        },
      ]),
      isNotNull,
    );
    expect(
      extraWorkHold([
        {'status': 'expired'},
        {'status': 'rejected'},
        {
          'status': 'approved',
          'payment_choice': 'add_to_balance',
          'payment_status': 'pending',
        },
        {
          'status': 'approved',
          'payment_choice': 'separate',
          'payment_status': 'paid',
        },
      ]),
      isNull,
    );
  });

  testWidgets(
    'two services keep their own quantities, paise and names on a small phone',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(340, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      VisitExtras? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await showModalBottomSheet<VisitExtras>(
                    context: context,
                    isScrollControlled: true,
                    builder: (_) => const ExtraServiceSheet(),
                  );
                },
                child: const Text('Add'),
              ),
            ),
          ),
        ),
      );
      Future<void> tap(String text) async {
        final target = find.text(text);
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      Future<void> edit(int n, String text) async {
        final field = find.byType(TextFormField).at(n);
        await tester.ensureVisible(field);
        await tester.enterText(field, text);
        await tester.pumpAndSettle();
      }

      await tap('Add');
      await edit(0, 'Extra rooms');
      await edit(1, 'Balcony');
      await edit(2, '2');
      await edit(3, '60.251');
      await tap('Send for approval');
      expect(result, isNull);
      await edit(3, '60.25');
      await tap('Another service');
      await edit(4, 'Window');
      await edit(6, '79.50');
      await edit(7, '20');
      expect(find.textContaining('₹200'), findsOneWidget);
      await tap('Send for approval');
      expect(result?.items, [
        {'description': 'Balcony', 'quantity': 2, 'unit_price': '60.25'},
        {'description': 'Window', 'quantity': 1, 'unit_price': '79.50'},
      ]);
      expect(result?.minutes, 20);
      expect(tester.takeException(), isNull);
    },
  );
}
