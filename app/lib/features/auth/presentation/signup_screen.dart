import 'package:flutter/material.dart';
import 'package:airway/core/network/auth_api.dart';
import 'package:airway/core/storage/secure_session_storage.dart';
import 'package:airway/features/auth/presentation/startup_gate.dart';
import 'package:airway/core/localization/airway_text.dart';

import 'auth_page.dart';
import 'phone_login_screen.dart';

class SignupScreen extends StatefulWidget {
  const SignupScreen({super.key});

  @override
  State<SignupScreen> createState() => _SignupScreenState();
}

class _SignupScreenState extends State<SignupScreen> {
  final _nameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  final _referralCodeController = TextEditingController();
  bool _loading = false;
  final _form = GlobalKey<FormState>();
  bool _security = false;
  bool _termsAccepted = false;
  bool _privacyAccepted = false;

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    _referralCodeController.dispose();
    super.dispose();
  }

  void _message(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _changeStep(bool security) {
    FocusScope.of(context).unfocus();
    setState(() => _security = security);
  }

  Future<void> _signup() async {
    if (_loading || !_form.currentState!.validate()) return;
    if (!_security) {
      _changeStep(true);
      return;
    }
    final name = _nameController.text.trim();
    final phone = _phoneController.text.trim();
    final email = _emailController.text.trim();
    final password = _passwordController.text;
    final confirmPassword = _confirmPasswordController.text;
    FocusScope.of(context).unfocus();
    if (!_termsAccepted || !_privacyAccepted) {
      _message(AirwayText.tr('Please accept the Terms & Conditions and Privacy Policy.', 'कृपया नियम और शर्तें तथा गोपनीयता नीति स्वीकार करें।'));
      return;
    }

    setState(() => _loading = true);

    try {
      final proof = await Navigator.of(context).push<String>(MaterialPageRoute(
        builder: (_) => PhoneLoginScreen(initialPhone: phone, purpose: PhonePurpose.registration),
      ));
      if (!mounted) return;
      if (proof == null) {
        setState(() => _loading = false);
        return;
      }
      final response = await AuthApi.register(
        idToken: proof,
        phone: '+91$phone',
        name: name,
        password: password,
        confirmPassword: confirmPassword,
        email: email.isEmpty ? null : email,
        referralCode: _referralCodeController.text.trim().isEmpty
            ? null
            : _referralCodeController.text.trim(),
        termsAccepted: _termsAccepted,
        privacyAccepted: _privacyAccepted,
      );
      await SecureSessionStorage.saveSession(
        accessToken: response['access'] as String,
        refreshToken: response['refresh'] as String,
      );
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const StartupGate()),
        (route) => false,
      );
    } on AuthApiException catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      _message(error.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
      _message(AirwayText.tr('Unable to register. Please try again.', 'रजिस्ट्रेशन नहीं हो सका। फिर से कोशिश करें।'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    return PopScope<Object?>(
      canPop: !_security && !_loading,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && _security && !_loading) _changeStep(false);
      },
      child: AuthPage(
        title: t('Create account', 'खाता बनाएँ'),
        step: _security ? 2 : 1,
        hint: _security
            ? t('Choose a password with at least 8 characters.', 'कम से कम 8 अक्षरों का पासवर्ड बनाएँ।')
            : t('Enter your contact details.', 'अपनी संपर्क जानकारी दर्ज करें।'),
        children: [
          AutofillGroup(
            child: Form(
              key: _form,
              child: Column(
                key: ValueKey(_security),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!_security) ...[
                    TextFormField(
                      controller: _nameController,
                      textCapitalization: TextCapitalization.words,
                      autofillHints: const [AutofillHints.name],
                      textInputAction: TextInputAction.next,
                      decoration: InputDecoration(
                        fillColor: Colors.white,
                        prefixIcon: const Icon(Icons.person_outline),
                        labelText: t('Full name', 'पूरा नाम'),
                        errorMaxLines: 3,
                      ),
                      validator: (value) => (value?.trim() ?? '').isEmpty
                          ? t('Enter your full name.', 'अपना पूरा नाम दर्ज करें।') : null,
                    ),
                    const SizedBox(height: 16),
                    AuthNumberField(controller: _phoneController, busy: _loading),
                    const SizedBox(height: 16),
                    TextFormField(
                      controller: _emailController,
                      autofillHints: const [AutofillHints.email],
                      keyboardType: TextInputType.emailAddress,
                      autocorrect: false,
                      textInputAction: TextInputAction.done,
                      onFieldSubmitted: (_) => _signup(),
                      decoration: InputDecoration(
                        fillColor: Colors.white,
                        prefixIcon: const Icon(Icons.mail_outline_rounded),
                        labelText: t('Email (optional)', 'ईमेल (वैकल्पिक)'),
                        errorMaxLines: 3,
                      ),
                      validator: (value) {
                        final email = value?.trim() ?? '';
                        if (email.isEmpty || RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(email)) return null;
                        return t('Enter a valid email address.', 'सही ईमेल पता दर्ज करें।');
                      },
                    ),
                    const SizedBox(height: 24),
                  ] else ...[
                    AuthPasswordField(
                      controller: _passwordController,
                      busy: _loading,
                      label: t('Password', 'पासवर्ड'),
                    ),
                    const SizedBox(height: 16),
                    AuthPasswordField(
                      controller: _confirmPasswordController,
                      match: _passwordController,
                      busy: _loading,
                      label: t('Confirm password', 'पासवर्ड की पुष्टि करें'),
                    ),
                    const SizedBox(height: 16),
                    RegistrationOptions(
                      referral: _referralCodeController,
                      referralHint: t(
                        'Enter your friend’s code to receive ₹100 after your first completed service.',
                        'पहली सेवा पूरी होने पर ₹100 पाने के लिए दोस्त का कोड दर्ज करें।',
                      ),
                      busy: _loading,
                      terms: _termsAccepted,
                      privacy: _privacyAccepted,
                      onTerms: (value) => setState(() => _termsAccepted = value),
                      onPrivacy: (value) => setState(() => _privacyAccepted = value),
                    ),
                    const SizedBox(height: 10),
                  ],
                  AuthAction(
                    label: _security ? t('Create account', 'खाता बनाएँ') : t('Continue', 'आगे बढ़ें'),
                    busy: _loading,
                    onPressed: _signup,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          TextButton(
            onPressed: _loading ? null : () {
              if (_security) {
                _changeStep(false);
              } else {
                Navigator.maybePop(context);
              }
            },
            child: Text(_security ? t('Edit contact details', 'संपर्क जानकारी बदलें')
                : t('Already have an account? Sign in', 'पहले से खाता है? लॉगिन करें')),
          ),
        ],
      ),
    );
  }
}
