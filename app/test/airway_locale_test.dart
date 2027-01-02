import 'dart:ui' show Locale;

import 'package:airway/core/localization/airway_locale.dart';
import 'package:airway/core/localization/airway_text.dart';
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
}
