import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;

/// Firebase Web options are public client settings, served only by the trusted
/// same-origin pilot endpoint. A misconfigured Firebase project must not break
/// password login or prevent opening either customer or worker dashboard.
class WebPhoneAuth {
  WebPhoneAuth._();
  static bool available = false;

  static Future<void> initialize() async {
    if (!kIsWeb || available) return;
    try {
      final uri = Uri.base.resolve('/api/v1/auth/phone-config/');
      final response = await http.get(uri).timeout(const Duration(seconds: 12));
      if (response.statusCode != 200) return;
      final body = jsonDecode(response.body);
      if (body is! Map || body['enabled'] != true) return;
      final config = body['config'];
      if (config is! Map || config['projectId'] != 'airway-acdaf') return;
      final apiKey = config['apiKey'];
      final appId = config['appId'];
      final sender = config['messagingSenderId'];
      final domain = config['authDomain'];
      if (apiKey is! String || apiKey.isEmpty ||
          appId is! String || !appId.contains(':web:') ||
          sender is! String || sender.isEmpty ||
          domain is! String || domain.isEmpty) return;
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp(options: FirebaseOptions(
          apiKey: apiKey,
          appId: appId,
          messagingSenderId: sender,
          projectId: 'airway-acdaf',
          authDomain: domain,
          storageBucket: config['storageBucket'] as String?,
        )).timeout(const Duration(seconds: 15));
      }
      // Django JWTs—not persistent Firebase browser sessions—authenticate AIRway.
      // Keep verification usable in browsers that restrict cross-site cookies.
      await FirebaseAuth.instance.setPersistence(Persistence.NONE)
          .timeout(const Duration(seconds: 8));
      available = true;
    } catch (_) {
      available = false;
    }
  }
}
