import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/features/account/presentation/legal_documents_screen.dart';

const _forest = Color(0xFF163E32);
const _paper = Color(0xFFFCFAF6);
const _muted = Color(0xFF52655D);
const _honey = Color(0xFFECC28C);
const _formWidth = 460.0;

class AuthPage extends StatelessWidget {
  const AuthPage({
    super.key,
    required this.title,
    required this.children,
    this.hint,
    this.step,
    this.totalSteps = 2,
  });

  final String title;
  final String? hint;
  final int? step;
  final int totalSteps;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).height < 700;
    final inset = MediaQuery.sizeOf(context).width < 360 ? 18.0 : 26.0;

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
            key: ValueKey(step),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            child: Column(children: [
              _LoginHeader(title: title, compact: compact, inset: inset),
              Padding(
                padding: EdgeInsets.fromLTRB(inset, compact ? 18 : 26, inset, 18),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: _formWidth),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    if (step != null) ...[
                      Row(children: [
                        Text(
                          AirwayText.tr('Step $step of $totalSteps', 'चरण $step / $totalSteps'),
                          style: const TextStyle(fontSize: 13, color: _forest, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(width: 14),
                        for (var i = 1; i <= totalSteps; i++)
                          Expanded(
                            child: AnimatedContainer(
                              duration: MediaQuery.disableAnimationsOf(context)
                                  ? Duration.zero : const Duration(milliseconds: 240),
                              margin: const EdgeInsets.only(left: 4),
                              height: 4,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(4),
                                color: i <= step! ? AirwayColors.primary : const Color(0xFFDFE6DF),
                              ),
                            ),
                          ),
                      ]),
                      const SizedBox(height: 18),
                    ],
                    if (hint != null) ...[
                      Text(hint!, style: const TextStyle(fontSize: 16, height: 1.45, color: _muted)),
                      const SizedBox(height: 20),
                    ],
                    ...children,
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

class AuthAction extends StatelessWidget {
  const AuthAction({super.key, required this.label, required this.busy, required this.onPressed});

  final String label;
  final bool busy;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return FilledButton(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 56),
        backgroundColor: _forest,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      onPressed: busy ? null : onPressed,
      child: busy
          ? SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(
                semanticsLabel: AirwayText.tr('Please wait', 'कृपया प्रतीक्षा करें'),
                strokeWidth: 2,
                color: _forest,
              ),
            )
          : Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Flexible(child: Text(label, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
              const SizedBox(width: 10),
              const Icon(Icons.arrow_forward_rounded, size: 20),
            ]),
    );
  }
}

class AuthNumberField extends StatelessWidget {
  const AuthNumberField({
    super.key,
    required this.controller,
    required this.busy,
    this.otp = false,
    this.submit,
  });

  final TextEditingController controller;
  final bool busy;
  final bool otp;
  final VoidCallback? submit;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    return TextFormField(
      controller: controller,
      enabled: !busy,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: otp ? TextInputType.number : TextInputType.phone,
      autofillHints: [otp ? AutofillHints.oneTimeCode : AutofillHints.telephoneNumberNational],
      textInputAction: submit == null ? TextInputAction.next : TextInputAction.done,
      onFieldSubmitted: submit == null ? null : (_) => submit!(),
      textAlign: otp ? TextAlign.center : TextAlign.start,
      style: otp ? const TextStyle(fontSize: 24, fontWeight: FontWeight.w700, letterSpacing: 5) : null,
      inputFormatters: [
        FilteringTextInputFormatter.digitsOnly,
        LengthLimitingTextInputFormatter(otp ? 6 : 10),
      ],
      decoration: InputDecoration(
        fillColor: Colors.white,
        labelText: otp ? t('6-digit OTP', '6 अंकों का OTP') : t('Mobile number', 'मोबाइल नंबर'),
        prefixIcon: otp ? null : const Icon(Icons.phone_outlined),
        prefixText: otp ? null : '+91  ',
        floatingLabelBehavior: otp ? FloatingLabelBehavior.always : FloatingLabelBehavior.auto,
        errorMaxLines: 3,
      ),
      validator: (value) {
        final digits = value?.trim() ?? '';
        if (otp) {
          return digits.length == 6 ? null : t('Enter all 6 digits.', 'सभी 6 अंक दर्ज करें।');
        }
        return RegExp(r'^[6-9]\d{9}$').hasMatch(digits)
            ? null : t('Enter a valid 10-digit mobile number.', 'सही 10 अंकों का मोबाइल नंबर दर्ज करें।');
      },
    );
  }
}

class AuthResendButton extends StatefulWidget {
  const AuthResendButton({super.key, required this.busy, required this.onResend});

  final bool busy;
  final VoidCallback onResend;

  @override
  State<AuthResendButton> createState() => _AuthResendButtonState();
}

class _AuthResendButtonState extends State<AuthResendButton> {
  late final Timer _timer;
  int _seconds = 30;

  @override
  void initState() {
    super.initState();
    final deadline = DateTime.now().add(Duration(seconds: _seconds));
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      final remaining = (deadline.difference(DateTime.now()).inMilliseconds / 1000).ceil();
      if (remaining <= 0) timer.cancel();
      setState(() => _seconds = remaining);
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final waiting = _seconds > 0;
    return TextButton(
      style: TextButton.styleFrom(disabledForegroundColor: _muted),
      onPressed: waiting || widget.busy ? null : widget.onResend,
      child: Text(waiting
          ? AirwayText.tr('Resend OTP in ${_seconds}s', '$_seconds सेकंड बाद फिर OTP भेजें')
          : AirwayText.tr('Resend OTP', 'OTP फिर से भेजें')),
    );
  }
}

class AuthPasswordField extends StatefulWidget {
  const AuthPasswordField({
    super.key,
    required this.controller,
    required this.busy,
    required this.label,
    this.match,
    this.submit,
  });

  final TextEditingController controller;
  final TextEditingController? match;
  final String label;
  final bool busy;
  final VoidCallback? submit;

  @override
  State<AuthPasswordField> createState() => _AuthPasswordFieldState();
}

class _AuthPasswordFieldState extends State<AuthPasswordField> {
  bool _hidden = true;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    return TextFormField(
      controller: widget.controller,
      enabled: !widget.busy,
      obscureText: _hidden,
      enableSuggestions: false,
      autocorrect: false,
      autofillHints: const [AutofillHints.newPassword],
      textInputAction: widget.submit == null ? TextInputAction.next : TextInputAction.done,
      onFieldSubmitted: widget.submit == null ? null : (_) => widget.submit!(),
      decoration: InputDecoration(
        labelText: widget.label,
        fillColor: Colors.white,
        errorMaxLines: 3,
        prefixIcon: const Icon(Icons.lock_outline_rounded),
        suffixIcon: IconButton(
          tooltip: _hidden ? t('Show password', 'पासवर्ड दिखाएँ') : t('Hide password', 'पासवर्ड छुपाएँ'),
          onPressed: widget.busy ? null : () => setState(() => _hidden = !_hidden),
          icon: Icon(_hidden ? Icons.visibility_off_outlined : Icons.visibility_outlined),
        ),
      ),
      validator: (value) {
        if (widget.match != null && widget.match!.text != value) {
          return t('Passwords do not match.', 'पासवर्ड मेल नहीं खाते।');
        }
        return (value?.length ?? 0) < 8
            ? t('Use at least 8 characters.', 'कम से कम 8 अक्षर रखें।') : null;
      },
    );
  }
}

class RegistrationOptions extends StatelessWidget {
  const RegistrationOptions({
    super.key,
    required this.referral,
    this.referralHint,
    required this.busy,
    required this.terms,
    required this.privacy,
    required this.onTerms,
    required this.onPrivacy,
  });

  final TextEditingController referral;
  final String? referralHint;
  final bool busy;
  final bool terms;
  final bool privacy;
  final ValueChanged<bool> onTerms;
  final ValueChanged<bool> onPrivacy;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      TextField(
        controller: referral,
        enabled: !busy,
        textCapitalization: TextCapitalization.characters,
        inputFormatters: [FilteringTextInputFormatter.allow(RegExp('[A-Za-z0-9]'))],
        decoration: InputDecoration(
          labelText: t('Referral code (optional)', 'रेफ़रल कोड (वैकल्पिक)'),
          prefixIcon: const Icon(Icons.card_giftcard_outlined),
          helperText: referralHint,
          helperMaxLines: 4,
          fillColor: Colors.white,
        ),
      ),
      const SizedBox(height: 12),
      CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        value: terms,
        onChanged: busy ? null : (value) => onTerms(value ?? false),
        controlAffinity: ListTileControlAffinity.leading,
        title: Text(t('I agree to the Terms & Conditions', 'मैं नियम और शर्तों से सहमत हूँ')),
      ),
      CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        value: privacy,
        onChanged: busy ? null : (value) => onPrivacy(value ?? false),
        controlAffinity: ListTileControlAffinity.leading,
        title: Text(t('I have read and agree to the Privacy Policy', 'मैंने गोपनीयता नीति पढ़ ली है और सहमत हूँ')),
      ),
      TextButton(
        onPressed: busy ? null : () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const LegalDocumentsScreen()),
        ),
        child: Text(t('Read Terms & Privacy', 'नियम और गोपनीयता पढ़ें')),
      ),
    ]);
  }
}

class _LoginHeader extends StatelessWidget {
  const _LoginHeader({required this.compact, required this.inset, required this.title});
  final String title;
  final bool compact;
  final double inset;

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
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
                      title,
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
