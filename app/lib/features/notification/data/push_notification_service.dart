import 'dart:async';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'job_alerts.dart';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:airway/firebase_options.dart';
import 'package:airway/features/notification/data/notification_api.dart';
import 'package:airway/core/storage/secure_session_storage.dart';

@pragma('vm:entry-point')
Future<void> airwayFirebaseBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );
}

class PushNotificationService {
  PushNotificationService._();

  static final FirebaseMessaging _messaging = FirebaseMessaging.instance;
  static StreamSubscription<String>? _tokenRefreshSubscription;
  static bool _initialized = false;

  // The web pilot uses in-app notifications and the existing offer polling.
  static Stream<RemoteMessage> get messages =>
      kIsWeb ? const Stream.empty() : FirebaseMessaging.onMessage;

  static Stream<RemoteMessage> get opened =>
      kIsWeb ? const Stream.empty() : FirebaseMessaging.onMessageOpenedApp;

  static Future<RemoteMessage?> initialMessage() =>
      kIsWeb ? Future.value(null) : _messaging.getInitialMessage();

  static void registerBackgroundHandler() {
    FirebaseMessaging.onBackgroundMessage(airwayFirebaseBackgroundHandler);
  }

  static int _generation = 0;
  static Future<void>? _initializing;

  static Future<void> forgetRegistration() async {
    _generation++;
    _initialized = false;
    _initializing = null;
    final subscription = _tokenRefreshSubscription;
    _tokenRefreshSubscription = null;
    await subscription?.cancel();
  }

  static Future<void> unregisterCurrentDevice() async {
    if (kIsWeb) return;
    await forgetRegistration();
    await JobAlerts.clear();
    try {
      final token = await _messaging.getToken().timeout(const Duration(seconds: 5));
      if (token != null && token.isNotEmpty) {
        await NotificationApi.unregisterDeviceToken(token).timeout(const Duration(seconds: 5));
      }
    } finally {
      // Invalidate on the device even if logout happens while the API is offline.
      await _messaging.deleteToken().timeout(const Duration(seconds: 5));
    }
  }

  static bool _allowed(NotificationSettings settings) =>
      settings.authorizationStatus == AuthorizationStatus.authorized ||
      settings.authorizationStatus == AuthorizationStatus.provisional;

  static Future<bool> notificationsEnabled() async {
    if (kIsWeb) return false;
    final preferred = await SecureSessionStorage.pushNotificationsEnabled();
    final settings = await _messaging.getNotificationSettings();
    return preferred && _allowed(settings);
  }

  static Future<bool> setNotificationsEnabled(bool enabled) async {
    if (kIsWeb) return false;
    if (!enabled) {
      await unregisterCurrentDevice();
      await SecureSessionStorage.setPushNotificationsEnabled(false);
      return true;
    }

    final settings = await _messaging.requestPermission(
      alert: true,
      badge: true,
      sound: true,
      provisional: false,
    );
    if (!_allowed(settings)) {
      return false;
    }

    final token = await _messaging.getToken();
    if (token == null || token.isEmpty) return false;
    await NotificationApi.registerDeviceToken(token);
    await SecureSessionStorage.setPushNotificationsEnabled(true);
    _listen(_generation);
    return true;
  }

  static void _listen(int generation) {
    _tokenRefreshSubscription ??= _messaging.onTokenRefresh.listen((value) {
      if (generation == _generation && value.isNotEmpty) {
        unawaited(NotificationApi.registerDeviceToken(value).catchError((Object _) {}));
      }
    });
    _initialized = true;
  }

  static Future<void> initializeForAuthenticatedUser() {
    if (kIsWeb || _initialized) return Future.value();
    final generation = _generation;
    return _initializing ??= _register(generation).whenComplete(() {
      if (generation == _generation) _initializing = null;
    });
  }

  static Future<void> _register(int generation) async {
    if (!await SecureSessionStorage.pushNotificationsEnabled() || generation != _generation) return;
    final settings = await _messaging.requestPermission(
      alert: true,
      badge: true,
      sound: true,
      provisional: false,
    );
    if (!_allowed(settings) || generation != _generation) return;
    final token = await _messaging.getToken().timeout(const Duration(seconds: 10));
    if (generation != _generation || token == null || token.isEmpty) return;
    await NotificationApi.registerDeviceToken(token);
    if (generation == _generation) _listen(generation);
  }
}
