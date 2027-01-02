import 'package:airway/core/network/platform_io.dart';

import 'package:flutter/services.dart';

/// Android handles the notification before a Flutter engine is available.
/// Only an offer ID crosses this channel. The worker API checks access on tap.
class JobAlerts {
  JobAlerts._();

  static const _channel = MethodChannel('airway/job_alerts');

  static Future<bool> _request(String method) async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>(method) ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> supported() => _request('supported');

  static Future<bool> openSettings() => _request('settings');

  static void listen(Future<void> Function()? onOpened) {
    if (!Platform.isAndroid) return;
    _channel.setMethodCallHandler(
      onOpened == null
          ? null
          : (call) async {
              if (call.method == 'opened') await onOpened();
            },
    );
  }

  static Future<int?> takeOffer() async {
    if (!Platform.isAndroid) return null;
    try {
      final value = await _channel.invokeMethod<String>('takeOffer');
      return int.tryParse(value ?? '');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<void> clear([int? id]) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('clear', id?.toString());
    } on MissingPluginException {
      // Older builds have no custom cards.
    } on PlatformException {
      // Notification cleanup must never invalidate a successful response.
    }
  }
}
