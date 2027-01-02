
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:airway/features/welcome/presentation/welcome_screen.dart';

void main() {
  testWidgets('AIRway welcome screen loads', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: WelcomeScreen(),
      ),
    );

    await tester.pumpAndSettle();
    expect(find.text('AIRway'), findsOneWidget);
    expect(
      find.text('Home services, made simple.'),
      findsOneWidget,
    );
    expect(find.text('Get started'), findsOneWidget);
    expect(
      find.byIcon(Icons.arrow_forward_rounded),
      findsOneWidget,
    );
  });

  testWidgets('Compact welcome allows scrolling to login', (tester) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(home: WelcomeScreen()));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Get started'));
    await tester.pumpAndSettle();
    expect(find.text('Get started').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
