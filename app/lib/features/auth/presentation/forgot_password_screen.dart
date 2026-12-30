import 'package:flutter/material.dart';
import 'phone_login_screen.dart';

class ForgotPasswordScreen extends StatelessWidget {
  const ForgotPasswordScreen({super.key, this.initialPhone = ''});
  final String initialPhone;

  @override
  Widget build(BuildContext context) => PhoneLoginScreen(
    initialPhone: initialPhone, purpose: PhonePurpose.reset,
  );
}
