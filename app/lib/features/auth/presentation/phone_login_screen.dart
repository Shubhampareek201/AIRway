import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:airway/features/auth/presentation/startup_gate.dart';
import 'package:airway/core/network/auth_api.dart';
import 'package:airway/core/storage/secure_session_storage.dart';
import 'package:airway/core/localization/airway_text.dart';

import 'auth_page.dart';
import 'reset_password_screen.dart';

enum PhonePurpose { signIn, registration, reset }

class PhoneLoginScreen extends StatefulWidget {
  const PhoneLoginScreen({super.key, this.initialPhone = '', this.purpose = PhonePurpose.signIn});
  final PhonePurpose purpose;
  final String initialPhone;

  @override
  State<PhoneLoginScreen> createState() => _PhoneLoginScreenState();
}

class _PhoneLoginScreenState extends State<PhoneLoginScreen> {
  late final _phoneController = TextEditingController(text: widget.initialPhone);
  final _otpController = TextEditingController();
  final _referralCodeController = TextEditingController();
  late final _auth = FirebaseAuth.instance;

  final _form = GlobalKey<FormState>();
  bool _loading = false;
  bool _termsAccepted = false;
  bool _privacyAccepted = false;
  bool _needsAccount = false;
  bool _verifying = false;
  int _request = 0;
  int? _resendToken;
  int _codeVersion = 0;
  String? _verificationId;
  User? _verifiedUser;
  String? _error;

  @override
  void dispose() {
    _phoneController.dispose();
    _otpController.dispose();
    _referralCodeController.dispose();
    super.dispose();
  }

  void _failed(String message) {
    if (!mounted) return;
    setState(() {
      _loading = false;
      _verifying = false;
      _error = message;
    });
  }

  void _changeNumber() {
    if (_loading) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _request++;
      _verificationId = null;
      _resendToken = null;
      _verifiedUser = null;
      _verifying = false;
      _needsAccount = false;
      _termsAccepted = false;
      _privacyAccepted = false;
      _otpController.clear();
      _referralCodeController.clear();
      _error = null;
    });
  }

  Future<void> _sendOtp({bool resend = false}) async {
    if (_loading || (!resend && !_form.currentState!.validate())) return;
    FocusScope.of(context).unfocus();
    final number = _phoneController.text.trim();
    if (widget.purpose == PhonePurpose.registration && number != widget.initialPhone) {
      _failed(AirwayText.tr('Go back to change your registration number.', 'नंबर बदलने के लिए वापस जाएँ।'));
      return;
    }
    final request = ++_request;
    // Firebase callbacks may arrive after the user has changed numbers.
    bool active() => mounted && request == _request && !_verifying && _verifiedUser == null;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await _auth.verifyPhoneNumber(
        phoneNumber: '+91$number',
        forceResendingToken: resend ? _resendToken : null,
        timeout: const Duration(seconds: 60),
        verificationCompleted: (credential) async {
          if (active()) await _signInWithCredential(credential);
        },
        verificationFailed: (error) {
          if (active()) {
            _failed(error.message ?? AirwayText.tr('Could not verify your number.', 'नंबर सत्यापित नहीं हो सका।'));
          }
        },
        codeSent: (verificationId, resendToken) {
          if (!mounted || request != _request || _verifiedUser != null) return;
          if (resend && !_verifying) _otpController.clear();
          setState(() {
            _verificationId = verificationId;
            _resendToken = resendToken;
            _codeVersion++;
            if (!_verifying) _loading = false;
          });
        },
        codeAutoRetrievalTimeout: (verificationId) {
          if (!active()) return;
          setState(() {
            _verificationId = verificationId;
            _loading = false;
          });
        },
      );
    } on FirebaseAuthException catch (error) {
      if (active()) _failed(error.message ?? AirwayText.tr('Could not request OTP.', 'OTP नहीं मिल सका।'));
    } catch (_) {
      if (active()) _failed(AirwayText.tr('Please try again.', 'फिर से कोशिश करें।'));
    }
  }

  Future<void> _verifyOtp() async {
    if (_loading || _verificationId == null || !_form.currentState!.validate()) return;
    await _signInWithCredential(PhoneAuthProvider.credential(
      verificationId: _verificationId!,
      smsCode: _otpController.text.trim(),
    ));
  }

  Future<void> _signInWithCredential(PhoneAuthCredential credential) async {
    if (!mounted || _verifying || _verifiedUser != null) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _verifying = true;
      _loading = true;
      _error = null;
    });
    try {
      final result = await _auth.signInWithCredential(credential);
      if (!mounted) return;
      final user = result.user;
      if (user == null || user.phoneNumber != '+91${_phoneController.text.trim()}') {
        _failed(AirwayText.tr('Verify your mobile number again.', 'अपना नंबर दोबारा सत्यापित करें।'));
        return;
      }
      _verifiedUser = user;
      await _completeLogin();
    } on FirebaseAuthException catch (error) {
      _failed(error.message ?? AirwayText.tr('Could not verify the OTP.', 'OTP सत्यापित नहीं हो सका।'));
    } catch (_) {
      _failed(AirwayText.tr('Could not verify the OTP. Try again.', 'OTP सत्यापित नहीं हो सका। फिर कोशिश करें।'));
    }
  }

  Future<void> _completeLogin() async {
    final user = _verifiedUser;
    if (user == null) return;
    if (_needsAccount && (!_termsAccepted || !_privacyAccepted)) {
      _failed(AirwayText.tr('Accept both policies to create an account.', 'खाता बनाने के लिए दोनों नीतियाँ स्वीकार करें।'));
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final token = await user.getIdToken();
      if (!mounted) return;
      if (token == null || token.isEmpty) {
        _failed(AirwayText.tr('Verify your number again.', 'अपना नंबर दोबारा सत्यापित करें।'));
        return;
      }
      if (widget.purpose != PhonePurpose.signIn) {
        // Only the recent SMS proof is needed, never a persistent Firebase login.
        await _auth.signOut();
        if (!mounted) return;
      }
      if (widget.purpose == PhonePurpose.registration) {
        Navigator.of(context).pop(token);
        return;
      }
      if (widget.purpose == PhonePurpose.reset) {
        await Navigator.of(context).push<void>(MaterialPageRoute(
          builder: (_) => ResetPasswordScreen(phone: user.phoneNumber!, idToken: token),
        ));
        if (mounted) {
          setState(() => _loading = false);
          _changeNumber();
        }
        return;
      }
      final code = _referralCodeController.text.trim();
      final response = await AuthApi.firebaseLogin(
        idToken: token,
        referralCode: code.isEmpty ? null : code,
        termsAccepted: _termsAccepted,
        privacyAccepted: _privacyAccepted,
      );
      if (!mounted) return;
      await SecureSessionStorage.saveSession(
        accessToken: response['access'] as String,
        refreshToken: response['refresh'] as String,
      );
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute<void>(builder: (_) => const StartupGate()),
        (_) => false,
      );
    } on AuthApiException catch (error) {
      if (!mounted) return;
      if (error.message == 'Accept the Terms & Conditions and Privacy Policy before creating your account.') {
        setState(() {
          _needsAccount = true;
          _loading = false;
          _verifying = false;
        });
      } else {
        _failed(error.message);
      }
    } catch (_) {
      _failed(AirwayText.tr('Could not sign in. Try again.', 'लॉगिन नहीं हो सका। फिर कोशिश करें।'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final sent = _verificationId != null;
    final verified = _verifiedUser != null;
    final phone = '+91 ${_phoneController.text.trim()}';
    final String title;
    final String hint;
    final String action;
    final VoidCallback submit;
    if (verified) {
      title = _needsAccount ? t('Create account', 'खाता बनाएँ') : t('Phone verified', 'नंबर सत्यापित');
      hint = _needsAccount
          ? t('Review the policies to register $phone.', '$phone के लिए खाता बनाने से पहले नीतियाँ पढ़ें।')
          : t('Continue with $phone.', '$phone से आगे बढ़ें।');
      action = _needsAccount ? t('Create account', 'खाता बनाएँ') : t('Continue', 'आगे बढ़ें');
      submit = _completeLogin;
    } else if (sent) {
      title = t('Verify OTP', 'OTP जाँचें');
      hint = t('Enter the 6-digit code sent to $phone.', '$phone पर भेजा गया 6 अंकों का कोड दर्ज करें।');
      action = t('Verify OTP', 'OTP सत्यापित करें');
      submit = _verifyOtp;
    } else {
      title = switch (widget.purpose) {
        PhonePurpose.reset => t('Reset password', 'पासवर्ड रीसेट करें'),
        PhonePurpose.registration => t('Confirm your number', 'नंबर की पुष्टि करें'),
        _ => t('SMS sign-in', 'SMS से लॉगिन'),
      };
      hint = t('Enter your mobile number to receive a one-time code.', 'OTP पाने के लिए अपना मोबाइल नंबर दर्ज करें।');
      action = t('Send OTP', 'OTP भेजें');
      submit = _sendOtp;
    }
    return AuthPage(
      title: title,
      hint: hint,
      step: verified ? null : (sent ? 2 : 1),
      totalSteps: widget.purpose == PhonePurpose.reset ? 3 : 2,
      children: [
        if (!verified)
          Form(
            key: _form,
            child: AuthNumberField(
              key: ValueKey((sent, _codeVersion)),
              controller: sent ? _otpController : _phoneController,
              busy: _loading || (!sent && widget.purpose == PhonePurpose.registration),
              otp: sent,
              submit: submit,
            ),
          ),
        if (_needsAccount)
          RegistrationOptions(
            referral: _referralCodeController,
            busy: _loading,
            terms: _termsAccepted,
            privacy: _privacyAccepted,
            onTerms: (value) => setState(() => _termsAccepted = value),
            onPrivacy: (value) => setState(() => _privacyAccepted = value),
          ),
        if (_error != null)
          Semantics(
            liveRegion: true,
            child: Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
          ),
        const SizedBox(height: 20),
        AuthAction(label: action, busy: _loading, onPressed: submit),
        const SizedBox(height: 10),
        if (sent && !verified)
          AuthResendButton(
            key: ValueKey(_codeVersion),
            busy: _loading,
            onResend: () => _sendOtp(resend: true),
          ),
        if (sent || verified)
          TextButton(
            onPressed: _loading ? null : () {
              if (widget.purpose == PhonePurpose.registration) {
                Navigator.pop(context);
              } else {
                _changeNumber();
              }
            },
            child: Text(t('Change mobile number', 'मोबाइल नंबर बदलें')),
          )
        else
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Text(
              t('By continuing, you consent to phone verification through Firebase.',
                'जारी रखकर आप Firebase के माध्यम से फ़ोन सत्यापन की सहमति देते हैं।'),
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 13, height: 1.5, color: Color(0xFF52655D)),
            ),
          ),
      ],
    );
  }
}
