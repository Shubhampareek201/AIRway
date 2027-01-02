import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:airway/features/auth/presentation/startup_gate.dart';
import 'package:airway/core/theme/airway_theme.dart';
import 'package:airway/core/localization/airway_locale.dart';
import 'package:airway/features/notification/data/push_notification_service.dart';
import 'package:airway/firebase_options.dart';
import 'package:airway/core/network/cloud_test.dart';
import 'package:airway/core/network/web_phone_auth.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  runApp(const AirwayStartup());
}

Future<void> _initialize() async {
  await AirwayLocale.initialize();
  if (CloudTest.enabled) await CloudTest.waitUntilReady();

  if (kIsWeb) {
    await WebPhoneAuth.initialize();
    return;
  }
  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );
  PushNotificationService.registerBackgroundHandler();
}

class AirwayStartup extends StatefulWidget {
  const AirwayStartup({super.key, this.initialize = _initialize});

  final Future<void> Function() initialize;

  @override
  State<AirwayStartup> createState() => _AirwayStartupState();
}

class _AirwayStartupState extends State<AirwayStartup> {
  late Future<bool> _ready = _tryStart();

  Future<bool> _tryStart() async {
    try {
      await widget.initialize().timeout(const Duration(seconds: CloudTest.enabled ? 160 : (kIsWeb ? 45 : 20)));
      return true;
    } catch (_) {
      // Always handle failures immediately, including before the next frame.
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<bool>(
      future: _ready,
      builder: (context, state) {
        if (state.connectionState == ConnectionState.done && state.data == true) {
          return const AirwayApp();
        }
        final failed = state.connectionState == ConnectionState.done;
        final hindi = AirwayLocale.current.languageCode == 'hi';
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AirwayTheme.light,
          home: Scaffold(
            body: SafeArea(child: Center(child: SingleChildScrollView(
              padding: const EdgeInsets.all(28),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                if (failed) ...[
                  const Icon(Icons.cloud_off_rounded, size: 42),
                  const SizedBox(height: 16),
                  Text(hindi ? 'AIRway शुरू नहीं हो पाया। कृपया फिर से कोशिश करें।'
                      : 'AIRway couldn’t start. Please try again.',
                      textAlign: TextAlign.center),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: () {
                      final attempt = _tryStart();
                      setState(() {
                        _ready = attempt;
                      });
                    },
                    icon: const Icon(Icons.refresh_rounded),
                    label: Text(hindi ? 'फिर से कोशिश करें' : 'Retry'),
                  ),
                ] else ...[
                  const CircularProgressIndicator.adaptive(),
                  if (CloudTest.enabled) ...[
                    const SizedBox(height: 16),
                    Text(hindi ? 'टेस्ट सर्वर से जुड़ रहे हैं। पहली बार एक मिनट लग सकता है।'
                        : 'Connecting to the test server. This can take a minute.',
                        textAlign: TextAlign.center),
                  ],
                ],
              ]),
            ))),
          ),
        );
      },
    );
  }
}

class AirwayApp extends StatelessWidget {
  const AirwayApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Locale>(
      valueListenable: AirwayLocale.notifier,
      builder: (context, locale, _) => MaterialApp(
        title: 'AIRway',
        debugShowCheckedModeBanner: false,
        theme: AirwayTheme.light,
        themeMode: ThemeMode.light,
        locale: locale,
        supportedLocales: const [Locale('en'), Locale('hi')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: const StartupGate(),
      ),
    );
  }
}
