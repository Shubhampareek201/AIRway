import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/network/auth_api.dart';
import 'package:airway/core/storage/secure_session_storage.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/features/account/presentation/legal_documents_screen.dart';
import 'package:airway/features/auth/data/google_sign_in_service.dart';
import 'package:airway/features/auth/presentation/forgot_password_screen.dart';
import 'package:airway/features/auth/presentation/phone_login_screen.dart';
import 'package:airway/features/auth/presentation/signup_screen.dart';
import 'package:airway/features/auth/presentation/startup_gate.dart';

const _forest = Color(0xFF163E32);
const _paper = Color(0xFFFCFAF6);
const _muted = Color(0xFF52655D);
const _honey = Color(0xFFECC28C);
const _formWidth = 460.0;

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
  bool _useEmail = false;
  bool _submitted = false;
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
    try {
      final response = method == _SignInMethod.google
          ? await _googleLogin()
          : await AuthApi.login(
              phone: _useEmail ? null : '+91${_phoneController.text.trim()}',
              email: _useEmail ? _emailController.text.trim() : null,
              password: _passwordController.text,
            );
      if (!mounted || response == null) return;
      await SecureSessionStorage.saveSession(
        accessToken: response['access'] as String,
        refreshToken: response['refresh'] as String,
      );
      if (!mounted) return;
      if (method == _SignInMethod.password) TextInput.finishAutofillContext();
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute<void>(builder: (_) => const StartupGate()),
        (_) => false,
      );
    } on AuthApiException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = AirwayText.tr('Could not sign in. Please try again.', 'लॉगिन नहीं हो सका। फिर से कोशिश करें।');
        });
      }
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final compact = MediaQuery.sizeOf(context).height < 700;
    final inset = MediaQuery.sizeOf(context).width < 360 ? 18.0 : 26.0;
    final disabled = _busy != null;
    final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(16));

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light.copyWith(
        systemNavigationBarColor: _paper,
        systemNavigationBarIconBrightness: Brightness.dark,
      ),
      child: Scaffold(
        backgroundColor: _paper,
        body: SafeArea(
          top: false,
          child: SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            child: Column(children: [
              _LoginHeader(compact: compact, inset: inset),
              Padding(
                padding: EdgeInsets.fromLTRB(inset, compact ? 18 : 26, inset, 18),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: _formWidth),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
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
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 10)),
                        onPressed: disabled ? null : () => _open(const ForgotPasswordScreen()),
                        child: Text(t('Forgot password?', 'पासवर्ड भूल गए?')),
                      ),
                    ),
                    if (_error != null)
                      Semantics(
                        liveRegion: true,
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: 14),
                          child: Text(_error!, style: const TextStyle(color: AirwayColors.error)),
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
                      onOtp: disabled ? null : () => _open(const PhoneLoginScreen()),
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
                  ]),
                ),
              ),
            ]),
          ),
        ),
      ),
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
  const _AlternativeMethods({required this.onOtp, required this.onGoogle, required this.signingIn});
  final VoidCallback? onOtp;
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
    final otp = OutlinedButton.icon(
      style: style,
      onPressed: onOtp,
      icon: const Icon(Icons.sms_outlined, size: 21),
      label: Text(AirwayText.tr('SMS OTP', 'मोबाइल OTP')),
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
    return LayoutBuilder(builder: (context, bounds) {
      if (bounds.maxWidth < 292 || MediaQuery.textScalerOf(context).scale(15) > 18) {
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          otp, const SizedBox(height: 10), google,
        ]);
      }
      return Row(children: [Expanded(child: otp), const SizedBox(width: 12), Expanded(child: google)]);
    });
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
  String _referral = '';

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
            TextField(
              textCapitalization: TextCapitalization.characters,
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp('[A-Za-z0-9]'))],
              onChanged: (value) => _referral = value,
              decoration: InputDecoration(
                labelText: t('Referral code (optional)', 'रेफ़रल कोड (वैकल्पिक)'),
                fillColor: Colors.white,
              ),
            ),
            const SizedBox(height: 8),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _terms,
              onChanged: (value) => setState(() => _terms = value ?? false),
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(t('I agree to the Terms & Conditions', 'मैं नियम और शर्तों से सहमत हूँ')),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _privacy,
              onChanged: (value) => setState(() => _privacy = value ?? false),
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(t('I have read and agree to the Privacy Policy', 'मैंने गोपनीयता नीति पढ़ ली है और सहमत हूँ')),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const LegalDocumentsScreen()),
              ),
              child: Text(t('Read Terms & Privacy', 'नियम और गोपनीयता पढ़ें')),
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _terms && _privacy ? () => Navigator.pop(context, _referral.trim()) : null,
              child: Text(t('Create account', 'खाता बनाएँ')),
            ),
          ],
        ),
      ),
    );
  }
}

class _LoginHeader extends StatelessWidget {
  const _LoginHeader({required this.compact, required this.inset});
  final bool compact;
  final double inset;

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    final t = AirwayText.tr;
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [_forest, AirwayColors.primary],
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: _formWidth + inset * 2),
            child: Stack(children: [
              Positioned.fill(
                child: Align(
                  alignment: Alignment.bottomRight,
                  child: FractionallySizedBox(
                    widthFactor: .45,
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(begin: reduced ? 1.0 : 0.0, end: 1.0),
                      curve: Curves.easeOutCubic,
                      duration: Duration(milliseconds: reduced ? 0 : 650),
                      builder: (context, value, child) => CustomPaint(
                        size: Size.fromHeight(compact ? 122 : 155),
                        painter: _Hillside(value),
                      ),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(inset, 6, inset, compact ? 28 : 36),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    if (Navigator.canPop(context))
                      IconButton(
                        tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                        onPressed: () => Navigator.maybePop(context),
                        style: IconButton.styleFrom(
                          foregroundColor: AirwayColors.cream,
                          backgroundColor: Colors.white.withValues(alpha: .1),
                        ),
                        icon: const Icon(Icons.arrow_back_rounded, size: 21),
                      ),
                    const SizedBox(width: 8),
                    const Flexible(child: Text('AIRway', style: TextStyle(
                      color: AirwayColors.cream, fontWeight: FontWeight.w800,
                      fontSize: 21, letterSpacing: -.6,
                    ))),
                  ]),
                  SizedBox(height: compact ? 12 : 24),
                  FractionallySizedBox(
                    widthFactor: .59,
                    child: Text(
                      t('Welcome back', 'फिर से स्वागत है'),
                      style: TextStyle(
                        color: AirwayColors.cream,
                        fontSize: compact ? 28 : 33,
                        height: 1.14,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -.7,
                      ),
                    ),
                  ),
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

// A short sunrise over the same cottage as the welcome illustration.
class _Hillside extends CustomPainter {
  const _Hillside(this.rise);
  final double rise;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / 200;
    final heightScale = size.height / 160;
    final factor = scale < heightScale ? scale : heightScale;
    canvas.translate((size.width - 200 * factor) / 2, size.height - 160 * factor);
    canvas.scale(factor);
    final paint = Paint();
    final sun = Offset(128, 49 + 56 * (1 - rise));
    canvas.drawCircle(sun, 39, paint..color = _honey.withValues(alpha: .11));
    canvas.drawCircle(sun, 28, paint..color = _honey);
    final ridge = Path()
      ..moveTo(0, 160)
      ..quadraticBezierTo(35, 64, 109, 83)
      ..quadraticBezierTo(161, 91, 200, 52)
      ..lineTo(200, 160)
      ..close();
    canvas.drawPath(ridge, paint..color = AirwayColors.sage);
    for (final x in [42.0, 159.0, 176.0]) {
      canvas.drawOval(
        Rect.fromCenter(center: Offset(x, 108), width: 18, height: x == 159 ? 95 : 65),
        paint..color = _forest,
      );
    }
    final cottage = Path()
      ..moveTo(57, 139)..lineTo(57, 96)..lineTo(89, 68)
      ..lineTo(121, 96)..lineTo(121, 139)..close();
    canvas.drawPath(cottage, paint..color = AirwayColors.cream);
    canvas.drawRect(const Rect.fromLTRB(121, 96, 146, 139), paint..color = const Color(0xFFDAB68E));
    final roof = Path()
      ..moveTo(87, 66)..lineTo(119, 66)..lineTo(152, 98)
      ..lineTo(119, 98)..lineTo(89, 72)..lineTo(58, 98)
      ..lineTo(49, 98)..close();
    canvas.drawPath(roof, paint..color = AirwayColors.clay);
    canvas.drawRRect(
      RRect.fromLTRBAndCorners(80, 104, 98, 140,
        topLeft: const Radius.circular(9), topRight: const Radius.circular(9)),
      paint..color = _forest,
    );
    for (final x in [64.0, 105.0, 128.0]) {
      canvas.drawRect(Rect.fromLTWH(x, 105, 10, 14), paint..color = _forest);
      canvas.drawRect(Rect.fromLTWH(x + 2, 107, 6, 10), paint..color = _honey);
    }
    final slope = Path()
      ..moveTo(0, 160)..quadraticBezierTo(27, 110, 85, 134)
      ..quadraticBezierTo(116, 139, 155, 119)
      ..quadraticBezierTo(186, 105, 200, 160)..close();
    canvas.drawPath(slope, paint..color = _forest);
    final path = Path()
      ..moveTo(80, 132)..lineTo(98, 132)
      ..quadraticBezierTo(97, 143, 137, 160)..lineTo(81, 160)
      ..quadraticBezierTo(93, 150, 80, 132);
    canvas.drawPath(path, paint..color = AirwayColors.cream);
    for (final point in const [Offset(47, 45), Offset(76, 20), Offset(178, 37)]) {
      canvas.save();
      canvas.translate(point.dx, point.dy);
      canvas.scale(rise);
      final star = Path()
        ..moveTo(0, -7)..quadraticBezierTo(1, -1, 5, 0)
        ..quadraticBezierTo(1, 1, 0, 7)..quadraticBezierTo(-1, 1, -5, 0)
        ..quadraticBezierTo(-1, -1, 0, -7);
      canvas.drawPath(star, paint..color = _honey);
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_Hillside oldDelegate) => oldDelegate.rise != rise;
}
