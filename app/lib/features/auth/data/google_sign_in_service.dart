import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:google_sign_in/google_sign_in.dart';

import 'package:airway/core/localization/airway_text.dart';

/// Only expose short SDK codes. Native messages can contain account details.
class GoogleSignInFailure implements Exception {
  GoogleSignInFailure(this.step, this.code) {
    if (!kDebugMode) return;
    debugPrint('AIRway Google sign-in [$step/$code]');
    if (code == '10' || code == 'developer_error') {
      debugPrint('Check the Android package and signing SHA-1 in Firebase, '
          'then refresh google-services.json for this build.');
    } else if (code == 'operation-not-allowed') {
      debugPrint('Check that the Google provider is enabled in Firebase Authentication.');
    }
  }

  final String step;
  final String code;

  String get message {
    final t = AirwayText.tr;
    final description = switch (code) {
      '10' || 'developer_error' || 'app-not-authorized' || 'invalid-api-key' =>
        t('Google sign-in is not configured for this app. Try another sign-in method.',
          'इस ऐप के लिए Google लॉगिन सेट नहीं है। किसी और तरीके से लॉगिन करें।'),
      'popup-blocked' || 'popup-closed-by-user' || 'cancelled-popup-request' =>
        t('Open AIRway in Safari or Chrome and allow the Google sign-in window, or use mobile OTP.',
          'AIRway को Safari या Chrome में खोलें और Google लॉगिन विंडो की अनुमति दें, या मोबाइल OTP इस्तेमाल करें।'),
      'operation-not-allowed' =>
        t('Google sign-in is disabled for this app.', 'इस ऐप में Google लॉगिन बंद है।'),
      '7' || 'network_error' || 'network-request-failed' =>
        t('Check your internet connection and try Google again.',
          'इंटरनेट कनेक्शन जाँचें और Google से फिर कोशिश करें।'),
      'too-many-requests' || 'quota-exceeded' =>
        t('Too many attempts. Please try again later.', 'कई बार कोशिश हो चुकी है। कुछ देर बाद फिर कोशिश करें।'),
      'account-exists-with-different-credential' =>
        t('Use the sign-in method you originally used for this email.',
          'इस ईमेल के लिए पहले इस्तेमाल किए गए तरीके से लॉगिन करें।'),
      'user-disabled' =>
        t('This account is disabled. Contact support.', 'यह खाता बंद है। सहायता टीम से संपर्क करें।'),
      'invalid-credential' || 'missing-credential' || 'missing-token' =>
        t('Google could not verify this sign-in. Select your account again.',
          'Google लॉगिन सत्यापित नहीं हो सका। अपना खाता फिर से चुनें।'),
      _ => t('Google sign-in failed. Select your account again or use another method.',
          'Google लॉगिन नहीं हो सका। खाता फिर से चुनें या दूसरे तरीके से लॉगिन करें।'),
    };
    return kDebugMode ? '$description [$step/$code]' : description;
  }
}

class GoogleSignInService {
  GoogleSignInService._();

  // Let the Android plugin use default_web_client_id from google-services.json
  // unless this build explicitly supplies the project's Web OAuth client ID.
  static const _webClientId = String.fromEnvironment('AIRWAY_GOOGLE_WEB_CLIENT_ID');
  static final _googleSignIn = GoogleSignIn(
    scopes: const ['email', 'profile'],
    serverClientId: _webClientId.isEmpty ? null : _webClientId,
  );

  static String _safeCode(String code) =>
      RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(code) ? code.toLowerCase() : 'unknown';

  static Future<T> _step<T>(String step, Future<T> Function() action) async {
    try {
      return await action();
    } on FirebaseAuthException catch (error) {
      throw GoogleSignInFailure(step, _safeCode(error.code));
    } on PlatformException catch (error) {
      // Android puts the Play Services status inside a sign_in_failed message.
      final status = RegExp(r'ApiException:\s*(\d{1,5})\b').firstMatch(error.message ?? '');
      throw GoogleSignInFailure(step, status?.group(1) ?? _safeCode(error.code));
    } catch (error) {
      throw GoogleSignInFailure(step, _safeCode(error.runtimeType.toString()));
    }
  }

  static Future<GoogleSignInAccount?> chooseAccount() async {
    // In google_sign_in 6.x, signIn() reuses currentUser without opening the
    // picker, even after a failed Firebase exchange or cancelled registration.
    if (_googleSignIn.currentUser != null) {
      await _step('google-reset', _googleSignIn.signOut);
    }
    return _step('google-account', _googleSignIn.signIn);
  }

  static Future<String?> signIn() async {
    if (kIsWeb) {
      final provider = GoogleAuthProvider()..setCustomParameters({'prompt': 'select_account'});
      final result = await _step('firebase-web-google', () => FirebaseAuth.instance.signInWithPopup(provider));
      final user = result.user;
      if (user == null) throw GoogleSignInFailure('firebase-web-google', 'missing-user');
      final token = await _step<String?>('firebase-token', () => user.getIdToken());
      if (token == null || token.isEmpty) {
        throw GoogleSignInFailure('firebase-token', 'missing-token');
      }
      return token;
    }
    final account = await chooseAccount();
    if (account == null) return null; // The user dismissed the picker.

    final google = await _step('google-token', () => account.authentication);
    final id = google.idToken;
    final access = google.accessToken;
    if ((id == null || id.isEmpty) && (access == null || access.isEmpty)) {
      throw GoogleSignInFailure('google-token', 'missing-credential');
    }

    final result = await _step('firebase-auth', () {
      final credential = id != null && id.isNotEmpty
          ? GoogleAuthProvider.credential(idToken: id)
          : GoogleAuthProvider.credential(accessToken: access);
      return FirebaseAuth.instance.signInWithCredential(credential);
    });
    final user = result.user;
    if (user == null) {
      throw GoogleSignInFailure('firebase-auth', 'missing-user');
    }

    // Django only accepts a Firebase ID token from this sign-in.
    final token = await _step<String?>('firebase-token', () async {
      final cached = await user.getIdToken();
      if (cached != null && cached.isNotEmpty) return cached;
      return user.getIdToken(true);
    });
    if (token == null || token.isEmpty) {
      throw GoogleSignInFailure('firebase-token', 'missing-token');
    }
    return token;
  }

  static Future<void> signOut() async {
    if (kIsWeb) {
      if (Firebase.apps.isNotEmpty) await FirebaseAuth.instance.signOut();
      return;
    }
    try {
      await _googleSignIn.signOut();
    } finally {
      await FirebaseAuth.instance.signOut();
    }
  }
}
