import 'package:flutter/foundation.dart' show kDebugMode, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/network/auth_api.dart';
import 'package:airway/core/network/web_phone_auth.dart';
import 'package:airway/core/storage/secure_session_storage.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/features/auth/data/google_sign_in_service.dart';
import 'package:airway/features/auth/presentation/forgot_password_screen.dart';
import 'package:airway/features/auth/presentation/phone_login_screen.dart';
import 'package:airway/features/auth/presentation/signup_screen.dart';
import 'package:airway/features/auth/presentation/startup_gate.dart';

import 'auth_page.dart';

const _forest = Color(0xFF163E32);
const _paper = Color(0xFFFCFAF6);
const _muted = Color(0xFF52655D);

enum _SignInMethod { password, google }

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _phoneController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _identityFocus = FocusNode();
  final _passwordFocus = FocusNode();
  final _form = GlobalKey<FormState>();
  _SignInMethod? _busy;
  bool _obscurePassword = true;
  bool _useEmail = kIsWeb;
  bool _submitted = false;
  bool _showPassword = kIsWeb;
  String? _error;

  @override
  void dispose() {
    _phoneController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _identityFocus.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  void _open(Widget page) {
    FocusScope.of(context).unfocus();
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
  }

  void _clearError() {
    if (_error != null) setState(() => _error = null);
  }

  String? _validateIdentity(String? input) {
    final value = input?.trim() ?? '';
    if (_useEmail) {
      if (!RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(value)) {
        return AirwayText.tr('Enter a valid email address.', 'सही ईमेल पता दर्ज करें।');
      }
    } else if (!RegExp(r'^[6-9]\d{9}$').hasMatch(value)) {
      return AirwayText.tr('Enter a valid 10-digit mobile number.', 'सही 10 अंकों का मोबाइल नंबर दर्ज करें।');
    }
    return null;
  }

  Future<Map<String, dynamic>?> _googleLogin() async {
    final token = await GoogleSignInService.signIn();
    if (!mounted || token == null) return null;
    try {
      return await AuthApi.firebaseLogin(idToken: token);
    } on AuthApiException catch (error) {
      // Only the server knows whether this Google identity needs registration.
      if (error.message != 'Accept the Terms & Conditions and Privacy Policy before creating your account.') {
        rethrow;
      }
      if (!mounted) return null;
      final referral = await showModalBottomSheet<String>(
        context: context,
        useSafeArea: true,
        isScrollControlled: true,
        backgroundColor: _paper,
        builder: (_) => const _GoogleRegistration(),
      );
      // Cancelling returns null. An empty string means consent without a referral.
      if (!mounted || referral == null) return null;
      return AuthApi.firebaseLogin(
        idToken: token,
        referralCode: referral.isEmpty ? null : referral,
        termsAccepted: true,
        privacyAccepted: true,
      );
    }
  }

  Future<void> _signIn(_SignInMethod method) async {
    if (_busy != null) return;
    if (method == _SignInMethod.password && !_submitted) {
      setState(() => _submitted = true);
    }
    if (method == _SignInMethod.password && !_form.currentState!.validate()) {
      final identity = _useEmail ? _emailController.text : _phoneController.text;
      (_validateIdentity(identity) == null ? _passwordFocus : _identityFocus).requestFocus();
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = method;
      _error = null;
    });
    var savingSession = false;
    try {
      final response = method == _SignInMethod.google
          ? await _googleLogin()
          : await AuthApi.login(
              phone: _useEmail ? null : '+91${_phoneController.text.trim()}',
              email: _useEmail ? _emailController.text.trim() : null,
              password: _passwordController.text,
            );
      if (!mounted || response == null) return;
      savingSession = true;
      await SecureSessionStorage.saveSession(
        accessToken: response['access'] as String,
        refreshToken: response['refresh'] as String,
      );
      if (!mounted) return;
      savingSession = false;
      if (method == _SignInMethod.password) TextInput.finishAutofillContext();
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute<void>(builder: (_) => const StartupGate()),
        (_) => false,
      );
    } on GoogleSignInFailure catch (error) {
      if (mounted) setState(() => _error = error.message);
    } on AuthApiException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (error) {
      if (!mounted) return;
      final t = AirwayText.tr;
      final message = savingSession
          ? t('Could not save your sign-in on this device. Please try again.',
              'इस डिवाइस पर लॉगिन सेव नहीं हुआ। फिर से कोशिश करें।')
          : t('Could not sign in to AIRway. Please try again.',
              'AIRway पर लॉगिन नहीं हो सका। फिर से कोशिश करें।');
      final step = savingSession ? 'session-storage' : 'airway-login';
      if (kDebugMode) debugPrint('AIRway ${method.name} [$step/${error.runtimeType}]');
      setState(() => _error = kDebugMode ? '$message [$step]' : message);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final compact = MediaQuery.sizeOf(context).height < 700;
    final disabled = _busy != null;
    final phoneAvailable = !kIsWeb || WebPhoneAuth.available;
    final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(16));

    return AuthPage(
      title: t('Welcome back', 'फिर से स्वागत है'),
      children: [
        if (phoneAvailable) ...[
          FilledButton.icon(
            style: FilledButton.styleFrom(minimumSize: const Size(48, 56), backgroundColor: _forest, shape: shape),
            icon: const Icon(Icons.sms_outlined),
            onPressed: disabled ? null : () => _open(PhoneLoginScreen(initialPhone: _phoneController.text)),
            label: Text(t('Continue with mobile OTP', 'मोबाइल OTP से आगे बढ़ें')),
          ),
          const SizedBox(height: 10),
          TextButton.icon(
            onPressed: disabled ? null : () => setState(() => _showPassword = !_showPassword),
            icon: Icon(_showPassword ? Icons.keyboard_arrow_up : Icons.lock_outline_rounded),
            label: Text(_showPassword ? t('Hide password sign-in', 'पासवर्ड लॉगिन छुपाएँ')
                : t('Sign in with password', 'पासवर्ड से लॉगिन करें')),
          ),
        ],
        if (_showPassword) ...[
          _LoginTabs(
            email: _useEmail,
            onChange: disabled ? null : (email) {
              if (_useEmail == email) return;
              setState(() {
                _useEmail = email;
                _submitted = false;
                _error = null;
              });
              if (_passwordFocus.hasFocus) _identityFocus.requestFocus();
            },
          ),
          SizedBox(height: compact ? 16 : 22),
          AutofillGroup(
            onDisposeAction: AutofillContextAction.cancel,
            child: Form(
              key: _form,
              onChanged: _clearError,
              autovalidateMode: _submitted
                  ? AutovalidateMode.onUserInteraction
                  : AutovalidateMode.disabled,
              child: Column(children: [
                TextFormField(
                  key: ValueKey(_useEmail),
                  enabled: !disabled,
                  focusNode: _identityFocus,
                  controller: _useEmail ? _emailController : _phoneController,
                  autocorrect: false,
                  keyboardType: _useEmail ? TextInputType.emailAddress : TextInputType.phone,
                  autofillHints: _useEmail
                      ? const [AutofillHints.username, AutofillHints.email]
                      : const [AutofillHints.telephoneNumberNational],
                  textInputAction: TextInputAction.next,
                  onFieldSubmitted: (_) => _passwordFocus.requestFocus(),
                  inputFormatters: _useEmail ? null : [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(10),
                  ],
                  validator: _validateIdentity,
                  decoration: InputDecoration(
                    fillColor: Colors.white,
                    labelText: _useEmail ? t('Email address', 'ईमेल पता') : t('Mobile number', 'मोबाइल नंबर'),
                    prefixIcon: Icon(_useEmail ? Icons.mail_outline_rounded : Icons.phone_outlined),
                    prefixText: _useEmail ? null : '+91  ',
                    errorMaxLines: 3,
                  ),
                ),
                const SizedBox(height: 16),
                TextFormField(
                  enabled: !disabled,
                  controller: _passwordController,
                  focusNode: _passwordFocus,
                  obscureText: _obscurePassword,
                  enableSuggestions: false,
                  autocorrect: false,
                  autofillHints: const [AutofillHints.password],
                  textInputAction: TextInputAction.done,
                  onFieldSubmitted: (_) => _signIn(_SignInMethod.password),
                  validator: (value) => value == null || value.isEmpty
                      ? t('Enter your password.', 'अपना पासवर्ड दर्ज करें।') : null,
                  decoration: InputDecoration(
                    labelText: t('Password', 'पासवर्ड'),
                    fillColor: Colors.white,
                    errorMaxLines: 3,
                    prefixIcon: const Icon(Icons.lock_outline_rounded),
                    suffixIcon: IconButton(
                      tooltip: _obscurePassword
                          ? t('Show password', 'पासवर्ड दिखाएँ')
                          : t('Hide password', 'पासवर्ड छुपाएँ'),
                      icon: Icon(_obscurePassword ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                      onPressed: disabled ? null : () => setState(() => _obscurePassword = !_obscurePassword),
                    ),
                  ),
                ),
              ]),
            ),
          ),
          if (!phoneAvailable) const SizedBox(height: 20) else
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 10)),
                onPressed: disabled ? null : () => _open(ForgotPasswordScreen(initialPhone: _phoneController.text)),
                child: Text(t('Forgot password?', 'पासवर्ड भूल गए?')),
              ),
            ),
          FilledButton(
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 56),
              backgroundColor: _forest,
              shape: shape,
            ),
            onPressed: disabled ? null : () => _signIn(_SignInMethod.password),
            child: _busy == _SignInMethod.password
                ? const _Progress()
                : Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Flexible(child: Text(t('Sign in', 'लॉगिन करें'),
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
                    const SizedBox(width: 10),
                    const Icon(Icons.arrow_forward_rounded, size: 20),
                  ]),
          ),
        ],
        if (_error != null)
          Semantics(
            liveRegion: true,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Text(_error!, style: const TextStyle(color: AirwayColors.error)),
            ),
          ),
        if (kIsWeb && !phoneAvailable)
          Padding(
            padding: const EdgeInsets.only(top: 20),
            child: Text(t(
              'Phone verification is not configured yet. Sign in with your existing AIRway email or mobile number and password.',
              'मोबाइल सत्यापन अभी उपलब्ध नहीं है। अपने मौजूदा AIRway ईमेल या मोबाइल नंबर और पासवर्ड से लॉगिन करें।'),
              textAlign: TextAlign.center,
              style: const TextStyle(color: _muted, height: 1.5, fontSize: 13)),
          )
        else ...[
          Padding(
            padding: EdgeInsets.symmetric(vertical: compact ? 14 : 22),
            child: Row(children: [
              const Expanded(child: Divider(color: AirwayColors.borderStrong)),
              Flexible(
                flex: 2,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Text(t('or continue with', 'या इससे जारी रखें'),
                    textAlign: TextAlign.center, style: const TextStyle(color: _muted, fontSize: 13)),
                ),
              ),
              const Expanded(child: Divider(color: AirwayColors.borderStrong)),
            ]),
          ),
          _AlternativeMethods(
            onGoogle: disabled ? null : () => _signIn(_SignInMethod.google),
            signingIn: _busy == _SignInMethod.google,
          ),
          SizedBox(height: compact ? 8 : 18),
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(t('New to AIRway?', 'AIRway पर नए हैं?'), style: const TextStyle(color: _muted)),
              TextButton(
                onPressed: disabled ? null : () => _open(const SignupScreen()),
                child: Text(t('Create account', 'खाता बनाएँ'),
                  style: const TextStyle(fontWeight: FontWeight.w800)),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

class _LoginTabs extends StatelessWidget {
  const _LoginTabs({required this.email, required this.onChange});
  final bool email;
  final ValueChanged<bool>? onChange;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero : const Duration(milliseconds: 200);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: AirwayColors.primarySoft,
      ),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Stack(children: [
          Positioned.fill(
            child: AnimatedAlign(
              alignment: email ? Alignment.centerRight : Alignment.centerLeft,
              duration: duration,
              curve: Curves.easeOutCubic,
              child: FractionallySizedBox(
                widthFactor: .5,
                heightFactor: 1,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: const [BoxShadow(color: Color(0x140D291F), blurRadius: 6, offset: Offset(0, 2))],
                  ),
                ),
              ),
            ),
          ),
          Row(children: [
            for (final isEmail in [false, true])
              Expanded(
                child: Semantics(
                  selected: email == isEmail,
                  child: TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: email == isEmail ? _forest : _muted,
                      minimumSize: const Size(0, 48),
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    onPressed: onChange == null ? null : () => onChange!(isEmail),
                    child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Icon(isEmail ? Icons.mail_outline_rounded : Icons.phone_outlined, size: 18),
                      const SizedBox(width: 7),
                      Flexible(child: Text(isEmail ? t('Email', 'ईमेल') : t('Phone', 'फ़ोन'),
                        style: TextStyle(fontWeight: email == isEmail ? FontWeight.w700 : FontWeight.w500))),
                    ]),
                  ),
                ),
              ),
          ]),
        ]),
      ),
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress();

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 20,
    child: CircularProgressIndicator(
      strokeWidth: 2,
      color: _forest,
      semanticsLabel: AirwayText.tr('Signing in', 'लॉगिन हो रहा है'),
    ),
  );
}

class _AlternativeMethods extends StatelessWidget {
  const _AlternativeMethods({required this.onGoogle, required this.signingIn});
  final VoidCallback? onGoogle;
  final bool signingIn;

  @override
  Widget build(BuildContext context) {
    final style = OutlinedButton.styleFrom(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
      foregroundColor: _forest,
      backgroundColor: Colors.white,
      side: const BorderSide(color: AirwayColors.borderStrong),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
    );
    final google = OutlinedButton.icon(
      style: style,
      onPressed: onGoogle,
      icon: signingIn ? const _Progress() : Image.asset(
        'assets/images/google_logo.png',
        width: 21,
        height: 21,
        excludeFromSemantics: true,
        errorBuilder: (_, _, _) => const Icon(Icons.g_mobiledata, size: 21),
      ),
      label: const Text('Google'),
    );
    return SizedBox(width: double.infinity, child: google);
  }
}

class _GoogleRegistration extends StatefulWidget {
  const _GoogleRegistration();

  @override
  State<_GoogleRegistration> createState() => _GoogleRegistrationState();
}

class _GoogleRegistrationState extends State<_GoogleRegistration> {
  bool _terms = false;
  bool _privacy = false;
  final _referral = TextEditingController();

  @override
  void dispose() {
    _referral.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(24, 4, 24, 24 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Expanded(child: Text(t('Create your AIRway account', 'अपना AIRway खाता बनाएँ'),
                  style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: _forest))),
              const CloseButton(),
            ]),
            const SizedBox(height: 16),
            RegistrationOptions(
              referral: _referral,
              busy: false,
              terms: _terms,
              privacy: _privacy,
              onTerms: (value) => setState(() => _terms = value),
              onPrivacy: (value) => setState(() => _privacy = value),
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _terms && _privacy ? () => Navigator.pop(context, _referral.text.trim()) : null,
              child: Text(t('Create account', 'खाता बनाएँ')),
            ),
          ],
        ),
      ),
    );
  }
}
