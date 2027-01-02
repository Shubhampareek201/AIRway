import 'package:airway/core/localization/airway_locale.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/features/welcome/presentation/welcome_screen.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/material.dart' show MaterialApp;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    AirwayLocale.notifier.value = const Locale('en');
  });

  test('starts in English on a Hindi device', () async {
    final platform = TestWidgetsFlutterBinding.instance.platformDispatcher;
    platform.localeTestValue = const Locale('hi', 'IN');
    addTearDown(platform.clearLocaleTestValue);
    await AirwayLocale.initialize();
    expect(AirwayLocale.current, const Locale('en'));
    expect(AirwayText.tr('Get started', 'शुरू करें'), 'Get started');
  });

  test('a cached account default cannot opt a device into Hindi', () async {
    FlutterSecureStorage.setMockInitialValues({
      'airway_language_preference': 'hi',
      'airway_access_token': 'test-session',
    });
    await AirwayLocale.initialize();
    expect(AirwayLocale.current, const Locale('en'));
    expect(
      await const FlutterSecureStorage().read(key: 'airway_access_token'),
      'test-session',
    );
  });

  test('manual choices take effect immediately and survive restart', () async {
    await AirwayLocale.saveLanguage('hi');
    expect(AirwayText.tr('Get started', 'शुरू करें'), 'शुरू करें');
    AirwayLocale.notifier.value = const Locale('en');
    await AirwayLocale.initialize();
    expect(AirwayLocale.current, const Locale('hi'));

    await AirwayLocale.saveLanguage('en');
    expect(AirwayLocale.current, const Locale('en'));
    AirwayLocale.notifier.value = const Locale('hi');
    await AirwayLocale.initialize();
    expect(AirwayLocale.current, const Locale('en'));
  });

  testWidgets('welcome switches both ways without a reload', (tester) async {
    await tester.pumpWidget(
      ValueListenableBuilder<Locale>(
        valueListenable: AirwayLocale.notifier,
        builder: (context, locale, _) => MaterialApp(
          locale: locale,
          supportedLocales: const [Locale('en'), Locale('hi')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: const WelcomeScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Get started'), findsOneWidget);

    Future<void> switchLanguage(String label) async {
      final button = find.text(label);
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    await switchLanguage('हिन्दी में देखें');
    expect(find.text('शुरू करें'), findsOneWidget);
    await switchLanguage('View in English');
    expect(find.text('Get started'), findsOneWidget);
  });
}
