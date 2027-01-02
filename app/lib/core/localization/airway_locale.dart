import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// AIRway starts in English unless the user picked a language on this device.
class AirwayLocale {
  AirwayLocale._();

  static const FlutterSecureStorage _storage = FlutterSecureStorage();

  // The old key also cached automatic account defaults. Use a separate key
  // so a legacy Hindi default cannot be mistaken for a manual selection.
  static const String _languageKey = 'airway_selected_language';

  static final ValueNotifier<Locale> notifier = ValueNotifier<Locale>(
    const Locale('en'),
  );

  static Locale get current => notifier.value;

  static Future<void> initialize() async {
    String? saved;
    try {
      saved = await _storage.read(key: _languageKey);
    } catch (_) {
      // The login screen must still open when storage is unavailable.
    }
    notifier.value = Locale(_normalize(saved));
  }

  /// Only the welcome switch and the language settings screen write here.
  static Future<void> saveLanguage(String language) async {
    final code = _normalize(language);
    notifier.value = Locale(code);
    await _storage.write(key: _languageKey, value: code);
  }

  static String _normalize(String? language) =>
      language?.trim().toLowerCase() == 'hi' ? 'hi' : 'en';
}
