import 'package:flutter/material.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/network/auth_api.dart';
import 'package:airway/features/auth/presentation/reset_password_screen.dart';

import 'auth_page.dart';

class ForgotPasswordScreen extends StatefulWidget {
  const ForgotPasswordScreen({super.key, this.initialPhone = ''});
  final String initialPhone;

  @override
  State<ForgotPasswordScreen> createState() => _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState extends State<ForgotPasswordScreen> {
  late final _phoneController = TextEditingController(text: widget.initialPhone);
  final _form = GlobalKey<FormState>();
  bool _loading = false;

  @override
  void dispose() {
    _phoneController.dispose();
    super.dispose();
  }

  void _message(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _sendOtp() async {
    final phone = _phoneController.text.trim();
    if (_loading || !_form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    setState(() => _loading = true);

    try {
      await AuthApi.forgotPassword(phone: '+91$phone');
      if (!mounted) return;
      setState(() => _loading = false);
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => ResetPasswordScreen(phone: '+91$phone')),
      );
    } on AuthApiException catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      _message(error.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
      _message(AirwayText.tr('Could not request an OTP. Please try again.', 'OTP नहीं मिल सका। फिर से कोशिश करें।'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    return AuthPage(
      title: t('Forgot password?', 'पासवर्ड भूल गए?'),
      step: 1,
      totalSteps: 3,
      hint: t('Enter your registered mobile number to request a reset code.',
          'पासवर्ड रीसेट करने के लिए अपना रजिस्टर्ड मोबाइल नंबर दर्ज करें।'),
      children: [
        Form(
          key: _form,
          child: AuthNumberField(controller: _phoneController, busy: _loading, submit: _sendOtp),
        ),
        const SizedBox(height: 24),
        AuthAction(label: t('Send OTP', 'OTP भेजें'), busy: _loading, onPressed: _sendOtp),
        const SizedBox(height: 10),
        TextButton(
          onPressed: _loading ? null : () => Navigator.maybePop(context),
          child: Text(t('Back to sign in', 'लॉगिन पर वापस जाएँ')),
        ),
      ],
    );
  }
}
