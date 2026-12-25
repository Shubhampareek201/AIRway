import 'package:flutter/material.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/network/auth_api.dart';
import 'package:airway/features/auth/presentation/login_screen.dart';

import 'auth_page.dart';

class ResetPasswordScreen extends StatefulWidget {
  final String phone;
  const ResetPasswordScreen({super.key, required this.phone});

  @override
  State<ResetPasswordScreen> createState() => _ResetPasswordScreenState();
}

class _ResetPasswordScreenState extends State<ResetPasswordScreen> {
  final _otpController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  bool _loading = false;
  final _form = GlobalKey<FormState>();
  bool _otpVerified = false;
  int _codeVersion = 0;

  @override
  void dispose() {
    _otpController.dispose();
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

  Future<void> _resendOtp() async {
    if (_loading || _otpVerified) return;
    FocusScope.of(context).unfocus();
    setState(() => _loading = true);
    try {
      await AuthApi.forgotPassword(phone: widget.phone);
      if (!mounted) return;
      _otpController.clear();
      setState(() => _codeVersion++);
    } on AuthApiException catch (error) {
      _message(error.message);
    } catch (_) {
      _message(AirwayText.tr('Could not request an OTP. Please try again.', 'OTP नहीं मिल सका। फिर से कोशिश करें।'));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _verifyOtp() async {
    final otp = _otpController.text.trim();
    if (_loading || !_form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    setState(() => _loading = true);

    try {
      await AuthApi.verifyOtp(phone: widget.phone, otp: otp);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _otpVerified = true;
      });
    } on AuthApiException catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      _message(error.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
      _message(AirwayText.tr('Could not verify the code. Try again.', 'कोड सत्यापित नहीं हो सका। फिर कोशिश करें।'));
    }
  }

  Future<void> _resetPassword() async {
    final otp = _otpController.text.trim();
    final password = _passwordController.text;
    final confirmPassword = _confirmPasswordController.text;

    if (_loading || !_form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();

    setState(() => _loading = true);

    try {
      await AuthApi.resetPassword(
        phone: widget.phone,
        otp: otp,
        newPassword: password,
        confirmNewPassword: confirmPassword,
      );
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
      title: _otpVerified ? t('New password', 'नया पासवर्ड') : t('Verify OTP', 'OTP जाँचें'),
      step: _otpVerified ? 3 : 2,
      totalSteps: 3,
      hint: _otpVerified
          ? t('Choose a password with at least 6 characters.', 'कम से कम 6 अक्षरों का पासवर्ड बनाएँ।')
          : t('Enter the 6-digit reset code for ${widget.phone}.',
              '${widget.phone} का 6 अंकों का रीसेट कोड दर्ज करें।'),
      children: [
        Form(
          key: _form,
          child: _otpVerified
              ? AutofillGroup(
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
                )
              : AuthNumberField(
                  key: ValueKey(_codeVersion),
                  controller: _otpController,
                  busy: _loading,
                  otp: true,
                  submit: _verifyOtp,
                ),
        ),
        const SizedBox(height: 24),
        AuthAction(
          label: _otpVerified ? t('Update password', 'पासवर्ड बदलें') : t('Verify OTP', 'OTP सत्यापित करें'),
          busy: _loading,
          onPressed: _otpVerified ? _resetPassword : _verifyOtp,
        ),
        const SizedBox(height: 10),
        if (!_otpVerified)
          AuthResendButton(key: ValueKey(_codeVersion), busy: _loading, onResend: _resendOtp),
        TextButton(
          onPressed: _loading ? null : () => Navigator.maybePop(context),
          child: Text(_otpVerified
              ? t('Start over', 'फिर से शुरू करें')
              : t('Change mobile number', 'मोबाइल नंबर बदलें')),
        ),
      ],
    );
  }
}
