import 'package:airway/features/notification/data/push_notification_service.dart';
import 'package:flutter/material.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/network/auth_api.dart';
import 'package:airway/features/auth/presentation/login_screen.dart';

import 'auth_page.dart';
import 'package:airway/core/storage/secure_session_storage.dart';

class ResetPasswordScreen extends StatefulWidget {
  final String phone, idToken;
  const ResetPasswordScreen({super.key, required this.phone, required this.idToken});

  @override
  State<ResetPasswordScreen> createState() => _ResetPasswordScreenState();
}

class _ResetPasswordScreenState extends State<ResetPasswordScreen> {
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  bool _loading = false;
  final _form = GlobalKey<FormState>();

  @override
  void dispose() {
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  void _message(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _resetPassword() async {
    final password = _passwordController.text;
    final confirmPassword = _confirmPasswordController.text;

    if (_loading || !_form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();

    setState(() => _loading = true);

    try {
      await AuthApi.resetPassword(
        phone: widget.phone,
        idToken: widget.idToken,
        newPassword: password,
        confirmNewPassword: confirmPassword,
      );
      await PushNotificationService.forgetRegistration();
      await SecureSessionStorage.clearSession();
      if (!mounted) return;
      _message(AirwayText.tr('Password updated. Sign in with your new password.', 'पासवर्ड बदल गया है। नए पासवर्ड से लॉगिन करें।'));
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const LoginScreen()),
        (route) => false,
      );
    } on AuthApiException catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      _message(error.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
      _message(AirwayText.tr('Could not update your password. Try again.', 'पासवर्ड नहीं बदला जा सका। फिर कोशिश करें।'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    return AuthPage(
      title: t('New password', 'नया पासवर्ड'),
      step: 3,
      totalSteps: 3,
      hint: t('Choose a password with at least 8 characters.', 'कम से कम 8 अक्षरों का पासवर्ड बनाएँ।'),
      children: [
        Form(
          key: _form,
          child: AutofillGroup(
                  child: Column(children: [
                    AuthPasswordField(
                      controller: _passwordController,
                      busy: _loading,
                      label: t('New password', 'नया पासवर्ड'),
                    ),
                    const SizedBox(height: 16),
                    AuthPasswordField(
                      controller: _confirmPasswordController,
                      match: _passwordController,
                      busy: _loading,
                      submit: _resetPassword,
                      label: t('Confirm password', 'पासवर्ड की पुष्टि करें'),
                    ),
                  ]),
                ),
        ),
        const SizedBox(height: 24),
        AuthAction(label: t('Update password', 'पासवर्ड बदलें'), busy: _loading, onPressed: _resetPassword),
        TextButton(
          onPressed: _loading ? null : () => Navigator.maybePop(context),
          child: Text(t('Start over', 'फिर से शुरू करें')),
        ),
      ],
    );
  }
}
