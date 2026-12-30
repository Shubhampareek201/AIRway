import 'package:airway/features/auth/presentation/forgot_password_screen.dart';
import 'package:airway/features/auth/presentation/phone_login_screen.dart';
import 'package:airway/features/auth/presentation/reset_password_screen.dart';
import 'package:airway/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Startup can retry without exposing provider diagnostics', (tester) async {
    var attempts = 0;
    await tester.pumpWidget(AirwayStartup(initialize: () async {
      attempts++;
      throw StateError('private configuration details');
    }));
    await tester.pumpAndSettle();
    expect(find.textContaining('private configuration'), findsNothing);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Invalid reset phone stays on the first step on small screens', (tester) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(home: ForgotPasswordScreen()));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '1234');
    await tester.ensureVisible(find.text('Send OTP'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send OTP'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a valid 10-digit mobile number.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Registration verifies the number chosen during sign-up', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: PhoneLoginScreen(
      purpose: PhonePurpose.registration, initialPhone: '9800000123',
    )));
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.enabled, isFalse);
    expect(field.controller!.text, '9800000123');
    expect(find.text('Send OTP'), findsOneWidget);
  });

  testWidgets('Password mismatch is caught before contacting the server', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: ResetPasswordScreen(
      phone: '+919800000123', idToken: 'not-a-real-credential',
    )));
    await tester.pumpAndSettle();
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.first, 'Example123!');
    await tester.enterText(fields.last, 'Different123!');
    await tester.ensureVisible(find.text('Update password'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Update password'));
    await tester.pumpAndSettle();
    expect(find.text('Passwords do not match.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
