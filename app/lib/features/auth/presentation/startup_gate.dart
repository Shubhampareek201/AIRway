import 'package:airway/core/localization/airway_text.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:airway/core/localization/airway_locale.dart';
import 'package:airway/core/network/auth_api.dart';
import 'package:airway/core/storage/secure_session_storage.dart';
import 'package:airway/features/location/data/location_api.dart';
import 'package:airway/features/location/presentation/location_selection_screen.dart';
import 'package:airway/features/customer/presentation/customer_home_screen.dart';
import 'package:airway/features/welcome/presentation/welcome_screen.dart';
import 'package:airway/features/auth/presentation/profile_completion_screen.dart';
import 'package:airway/features/worker/presentation/worker_application_screen.dart';
import 'package:airway/features/worker/presentation/worker_dashboard_screen.dart';
import 'package:airway/features/notification/data/push_notification_service.dart';

/// Determines whether the customer needs authentication, profile completion,
/// an address, or can continue into the app. It never treats network errors as logout.
class StartupGate extends StatefulWidget {
  const StartupGate({super.key});

  @override
  State<StartupGate> createState() => _StartupGateState();
}

/// Represents the startup decision with worker profile data if applicable
class _StartupRoute {
  final int route;
  final Map<String, dynamic>? workerProfile;

  _StartupRoute(this.route, {this.workerProfile});
}

class _StartupGateState extends State<StartupGate> {
  late Future<_StartupRoute> _startup;
  bool _introComplete = false;

  static const int routeWelcome = 0;
  static const int routeLocation = 1;
  static const int routeCustomerHome = 2;
  static const int routeProfileComplete = 3;
  static const int routeWorkerDashboard = 4;
  static const int routeWorkerRejected = 6;

  @override
  void initState() {
    super.initState();
    _startup = _decide();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      if (!MediaQuery.disableAnimationsOf(context)) {
        await Future<void>.delayed(const Duration(milliseconds: 850));
      }
      if (mounted) setState(() => _introComplete = true);
    });
  }

  Future<_StartupRoute> _decide() async {
    final session = await SecureSessionStorage.readSession();
    if (session == null) return _StartupRoute(routeWelcome);

    if (!await AuthApi.validateSession(accessToken: session.accessToken)) {
      final refreshed = await AuthApi.refreshSession(
        refreshToken: session.refreshToken,
      );
      if (refreshed == null) {
        await SecureSessionStorage.clearSession();
        return _StartupRoute(routeWelcome);
      }
      await SecureSessionStorage.saveSession(
        accessToken: refreshed['access'] as String,
        refreshToken: refreshed['refresh'] as String? ?? session.refreshToken,
      );
    }

    // The dashboard also registers when opened directly. Never hold up navigation
    // for the OS permission prompt or a slow push registration.
    unawaited(PushNotificationService.initializeForAuthenticatedUser().catchError((_) {}));

    // Check if profile is complete via /me/ endpoint
    Map<String, dynamic>? meResponse;
    try {
      meResponse = await LocationApi.request('/api/v1/auth/me/') as Map<String, dynamic>?;
    } catch (_) {
      // If /me/ fails, continue to address check
    }

    if (meResponse != null) {
      AirwayLocale.setLanguage(meResponse['language']?.toString() ?? 'hi');
      // A worker profile can remain attached to an account after switching
      // back to customer mode. Route by the account's explicit active mode,
      // never by the mere existence/approval of a worker profile.
      final activeMode = meResponse['active_mode']?.toString() ?? 'customer';
      final workerProfile = meResponse['worker_profile'];

      if (activeMode == 'worker' && workerProfile is Map) {
        final wp = Map<String, dynamic>.from(workerProfile);
        final workerStatus = wp['status']?.toString();

        if (workerStatus == 'approved') {
          return _StartupRoute(routeWorkerDashboard, workerProfile: wp);
        }
        if (workerStatus == 'rejected') {
          return _StartupRoute(routeWorkerRejected, workerProfile: wp);
        }
      }

      final workerStatus = workerProfile is Map
          ? workerProfile['status']?.toString()
          : null;
      if (meResponse['profile_complete'] == false && workerStatus != 'pending') {
        return _StartupRoute(routeProfileComplete);
      }
    }

    final response = await LocationApi.request('/api/v1/auth/addresses/');
    final list = response is List
        ? response
        : response is Map ? response['results'] : null;
    if (list is! List) throw const FormatException('Invalid address list.');
    // Empty -> location setup; saved address -> customer home.
    return _StartupRoute(list.isEmpty ? routeLocation : routeCustomerHome);
  }

  Widget _buildWorkerRejectedScreen(Map<String, dynamic> workerProfile) {
    final rejectionReason = workerProfile['rejection_reason'] as String?;
    return Scaffold(
      appBar: AppBar(title: Text(AirwayText.tr('Application Not Approved', 'आवेदन मंज़ूर नहीं हुआ'))),
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.cancel, size: 64, color: Colors.red),
                const SizedBox(height: 20),
                Text(
                  AirwayText.tr('Application Rejected', 'आवेदन अस्वीकार हुआ'),
                  style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 12),
                if (rejectionReason != null && rejectionReason.isNotEmpty) ...[
                  Text(
                    AirwayText.tr('Reason: $rejectionReason', 'कारण: $rejectionReason'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.grey),
                  ),
                  const SizedBox(height: 16),
                ] else ...[
                  Text(
                    AirwayText.tr('Your worker application was not approved.', 'आपका वर्कर आवेदन मंज़ूर नहीं हुआ।'),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.grey),
                  ),
                  const SizedBox(height: 16),
                ],
                Text(
                  AirwayText.tr('View your application for details or continue using AIRway as a customer.', 'जानकारी के लिए आवेदन देखें या ग्राहक के रूप में AIRway इस्तेमाल करें।'),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey),
                ),
                const SizedBox(height: 24),
                ElevatedButton.icon(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const WorkerApplicationScreen()),
                    );
                  },
                  icon: const Icon(Icons.assignment_outlined),
                  label: Text(AirwayText.tr('View application', 'आवेदन देखें')),
                ),
                const SizedBox(height: 12),
                TextButton(
                  onPressed: () {
                    Navigator.of(context).pushAndRemoveUntil(
                      MaterialPageRoute(builder: (_) => const CustomerHomeScreen()),
                      (route) => false,
                    );
                  },
                  child: Text(AirwayText.tr('Switch to Customer Mode', 'ग्राहक मोड पर जाएँ')),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_StartupRoute>(
      future: _startup,
      builder: (context, snapshot) {
        final ready = _introComplete && snapshot.connectionState == ConnectionState.done;
        return AnimatedSwitcher(
          duration: Duration(milliseconds: MediaQuery.disableAnimationsOf(context) ? 0 : 280),
          child: ready ? _destination(snapshot) : const AirwayEntrance(),
        );
      },
    );
  }

  // Only show the configured origin and known failure categories. A response
  // body, request headers or a session-storage exception can contain user data.
  String _debugStartupHint(Object? error) {
    final api = Uri.tryParse(AuthApi.baseUrl);
    if (api == null || api.host.isEmpty || !['http', 'https'].contains(api.scheme)) {
      return 'Check AIRWAY_API_BASE_URL. A full HTTP or HTTPS URL is required.';
    }
    final message = error is AuthApiException ? error.message : error.toString();
    final status = RegExp(
      r'^(?:Exception: )?(?:Session validation failed|Session refresh failed|AIRway request failed) \((\d{3})\)',
    ).firstMatch(message)?.group(1);
    final String hint;
    if (status == '400') {
      hint = 'HTTP 400. Check the request and Django ALLOWED_HOSTS.';
    } else if (status != null) {
      hint = 'HTTP $status. Check the Django terminal for the failed request.';
    } else if (error is SocketException || error is TimeoutException ||
        message == 'Cannot connect to AIRway server.' ||
        message == 'AIRway server did not respond in time.') {
      hint = api.host == '127.0.0.1' || api.host == 'localhost'
          ? 'Server unreachable. On Android USB, check Django and repeat adb reverse tcp:${api.port} tcp:${api.port}.'
          : 'Server unreachable. Check the laptop IP. For Android USB use Run-LocalAndroid.ps1.';
    } else if (error is FormatException || error is AuthApiException) {
      hint = 'Unexpected API response. Check the backend and session configuration.';
    } else {
      hint = 'Startup failed (${error.runtimeType}). Check the app logs.';
    }
    return 'Debug API · ${api.origin}\n$hint';
  }

  Widget _destination(AsyncSnapshot<_StartupRoute> snapshot) {
    if (snapshot.hasError) {
      return Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.wifi_off_outlined, size: 40),
                  const SizedBox(height: 14),
                  Text(AirwayText.tr('Unable to connect to AIRway.', 'AIRway से कनेक्ट नहीं हो पाया।')),
                  if (kDebugMode) ...[
                    const SizedBox(height: 10),
                    Text(
                      _debugStartupHint(snapshot.error),
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: () {
                      setState(() {
                        _startup = _decide();
                      });
                    },
                    child: Text(AirwayText.tr('Retry', 'फिर कोशिश करें')),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final route = snapshot.data!;
    switch (route.route) {
      case routeWelcome:
        return const WelcomeScreen();
      case routeLocation:
        return const LocationSelectionScreen();
      case routeCustomerHome:
        return const CustomerHomeScreen();
      case routeProfileComplete:
        return const ProfileCompletionScreen();
      case routeWorkerDashboard:
        return const WorkerDashboardScreen();
      case routeWorkerRejected:
        return _buildWorkerRejectedScreen(route.workerProfile!);
      default:
        return Scaffold(body: Center(child: Text(AirwayText.tr('Unable to start AIRway.', 'AIRway शुरू नहीं हो पाया।'))));
    }
  }
}
