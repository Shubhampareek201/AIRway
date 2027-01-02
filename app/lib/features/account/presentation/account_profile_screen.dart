import 'package:airway/core/widgets/customer_ui.dart';
import 'package:airway/core/network/platform_io.dart';
import 'package:airway/core/localization/airway_text.dart';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/features/account/data/account_api.dart';

class AccountProfileScreen extends StatefulWidget {
  final bool workerMode;

  const AccountProfileScreen({super.key, this.workerMode = false});

  @override
  State<AccountProfileScreen> createState() => _AccountProfileScreenState();
}

class _AccountProfileScreenState extends State<AccountProfileScreen> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _email = TextEditingController();
  Map<String, dynamic>? _profile;
  File? _photo;
  String? _gender;
  bool _loading = true;
  bool _saving = false;
  String? _error;
  bool _confirming = false;
  String? _originalGender;

  bool get _dirty => _profile != null && (
    _photo != null || _gender != _originalGender ||
    _name.text.trim() != (_profile?['name']?.toString() ?? '').trim() ||
    _email.text.trim() != (_profile?['email']?.toString() ?? '').trim()
  );

  Future<void> _confirmDiscard() async {
    if (_saving || _confirming || !_dirty) return;
    _confirming = true;
    final t = AirwayText.tr;
    final discard = await showDialog<bool>(
      context: context, builder: (dialog) => AlertDialog(
        scrollable: true,
        title: Text(t('Discard changes?', 'बदलाव हटाएँ?')),
        content: Text(t('Your profile has unsaved edits.', 'आपके बदलाव अभी सेव नहीं हुए हैं।')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false),
            child: Text(t('Keep editing', 'बदलते रहें'))),
          FilledButton(onPressed: () => Navigator.pop(dialog, true),
            child: Text(t('Discard', 'बदलाव हटाएँ'))),
        ],
      ),
    );
    _confirming = false;
    if (mounted && discard == true) Navigator.of(context).pop(false);
  }

  static const _genders = <String, String>{
    'male': 'Male',
    'female': 'Female',
    'other': 'Other',
    'prefer_not_to_say': 'Prefer not to say',
  };

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await AccountApi.fetchProfile();
      final profile = <String, dynamic>{
        ...data,
        if (data['user'] is Map) ...Map<String, dynamic>.from(data['user'] as Map),
      };
      if (!mounted) return;
      setState(() {
        _profile = profile;
        _name.text = profile['name']?.toString() ?? '';
        _email.text = profile['email']?.toString() ?? '';
        final gender = profile['gender']?.toString();
        _gender = _genders.containsKey(gender) ? gender : null;
        _originalGender = _gender;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  Future<void> _choosePhoto() async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined),
              title: Text(AirwayText.tr('Take a photo', 'फ़ोटो लें')),
              onTap: () => Navigator.pop(sheetContext, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: Text(AirwayText.tr('Choose from gallery', 'गैलरी से चुनें')),
              onTap: () => Navigator.pop(sheetContext, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return;
    try {
      final picked = await ImagePicker().pickImage(
        source: source,
        imageQuality: 82,
        maxWidth: 1200,
        maxHeight: 1200,
      );
      if (picked == null || !mounted) return;
      final file = pickedFile(picked);
      if (await file.length() > 5 * 1024 * 1024) {
        _message(AirwayText.tr('Choose an image smaller than 5 MB.', '5 MB से छोटी इमेज चुनें।'));
        return;
      }
      if (mounted) setState(() => _photo = file);
    } catch (_) {
      _message(AirwayText.tr('Could not open the photo gallery. Please try again.', 'फ़ोटो गैलरी नहीं खुल सकी। फिर से कोशिश करें।'));
    }
  }

  Future<void> _save() async {
    if (_saving || !_dirty || !_formKey.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    setState(() => _saving = true);
    try {
      await AccountApi.updateProfile(
        data: {
          'name': _name.text.trim(),
          'email': _email.text.trim(),
          if (_gender != null) 'gender': _gender,
        },
        photo: _photo,
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      _message(error.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _message(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Widget _avatar() {
    final photo = _photo;
    final workerProfile = _profile?['worker_profile'];
    final photoUrl = widget.workerMode && workerProfile is Map
        ? workerProfile['photo_url']?.toString()
        : _profile?['photo_url']?.toString();
    Widget image;
    if (photo != null) {
      image = Image(image: pickedImage(photo), width: 84, height: 84, fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => _avatarFallback());
    } else if (photoUrl != null && photoUrl.isNotEmpty) {
      image = Image.network(
        photoUrl,
        width: 84,
        height: 84,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => _avatarFallback(),
      );
    } else {
      image = _avatarFallback();
    }
    return ClipOval(child: SizedBox(width: 84, height: 84, child: image));
  }

  Widget _avatarFallback() => Container(
    color: AirwayColors.primary.withValues(alpha: 0.12),
    alignment: Alignment.center,
    child: const Icon(Icons.person_rounded, size: 48, color: AirwayColors.primary),
  );

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final phone = _profile?['phone']?.toString() ?? t('Not available', 'उपलब्ध नहीं');
    final save = FilledButton(
      style: CustomerUi.primary,
      onPressed: _saving || !_dirty ? null : _save,
      child: AnimatedSwitcher(
        duration: CustomerUi.motion(context),
        child: _saving
            ? const SizedBox.square(dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
            : Text(t('Save changes', 'बदलाव सेव करें')),
      ),
    );
    InputDecoration field(String label, IconData icon) => InputDecoration(
      labelText: label, prefixIcon: Icon(icon, size: 20),
      labelStyle: CustomerUi.detail.copyWith(fontSize: 13),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(13)),
      enabledBorder: OutlineInputBorder(
        borderSide: const BorderSide(color: CustomerUi.line),
        borderRadius: BorderRadius.circular(13),
      ),
    );
    return PopScope(
      canPop: !_saving && !_dirty,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _confirmDiscard();
      },
      child: Scaffold(
        backgroundColor: Colors.white,
        appBar: CustomerUi.bar(t('Personal information', 'व्यक्तिगत जानकारी')),
        body: SafeArea(top: false, child: CustomerUi.frame(
          _loading ? const Center(child: CircularProgressIndicator())
            : _error != null ? ListView(children: [
                CustomerMessage(
                  icon: Icons.cloud_off_outlined,
                  title: t('Could not load your profile', 'प्रोफ़ाइल लोड नहीं हुई'),
                  detail: t('Check your connection and try again.', 'कनेक्शन जाँचें और फिर कोशिश करें।'),
                  action: t('Retry', 'फिर कोशिश करें'), onPressed: _load,
                ),
              ])
            : Form(
                key: _formKey,
                autovalidateMode: AutovalidateMode.onUserInteraction,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(18, 6, 18, 24),
                  keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    CustomerPanel(
                      color: CustomerUi.soft,
                      child: Column(children: [
                        AnimatedSwitcher(
                          duration: CustomerUi.motion(context),
                          child: KeyedSubtree(key: ValueKey(_photo), child: _avatar()),
                        ),
                        if (!widget.workerMode) ...[
                          Wrap(alignment: WrapAlignment.center, children: [
                            TextButton.icon(
                              onPressed: _saving ? null : _choosePhoto,
                              icon: const Icon(Icons.photo_camera_outlined, size: 18),
                              label: Text(t('Change profile photo', 'प्रोफ़ाइल फ़ोटो बदलें')),
                            ),
                            if (_photo != null) TextButton(
                              onPressed: _saving ? null : () => setState(() => _photo = null),
                              child: Text(t('Undo', 'पहले जैसी करें')),
                            ),
                          ]),
                          Text(_photo == null
                              ? t('Camera or gallery · Up to 5 MB', 'कैमरा या गैलरी · 5 MB तक')
                              : t('New photo selected. Save to apply.', 'नई फ़ोटो चुनी गई। बदलाव सेव करें।'),
                              style: CustomerUi.detail, textAlign: TextAlign.center),
                        ] else ...[
                          const SizedBox(height: 10),
                          Text(t('Worker photos require verification. Update yours in Work profile details.',
                              'वर्कर फ़ोटो का सत्यापन ज़रूरी है। वर्क प्रोफ़ाइल में इसे बदलें।'),
                              style: CustomerUi.detail, textAlign: TextAlign.center),
                        ],
                      ]),
                    ),
                    const SizedBox(height: 20),
                    Text(t('Your details', 'आपकी जानकारी'), style: CustomerUi.heading),
                    const SizedBox(height: 14),
                    TextFormField(
                      enabled: !_saving, controller: _name,
                      autofillHints: const [AutofillHints.name],
                      textCapitalization: TextCapitalization.words, textInputAction: TextInputAction.next,
                      onChanged: (_) => setState(() {}),
                      decoration: field(t('Full name', 'पूरा नाम'), Icons.person_outline_rounded),
                      validator: (value) => value == null || value.trim().isEmpty
                          ? t('Please enter your name.', 'अपना नाम लिखें।')
                          : value.trim().length > 150
                              ? t('Use up to 150 characters.', 'अधिकतम 150 अक्षर लिखें।') : null,
                    ),
                    const SizedBox(height: 16),
                    TextFormField(
                      enabled: !_saving, controller: _email, keyboardType: TextInputType.emailAddress,
                      autofillHints: const [AutofillHints.email],
                      textInputAction: TextInputAction.done,
                      onChanged: (_) => setState(() {}),
                      decoration: field(t('Email address (optional)', 'ईमेल पता (वैकल्पिक)'), Icons.email_outlined),
                      validator: (value) {
                        final email = value?.trim() ?? '';
                        if (email.isEmpty) return null;
                        return RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(email)
                            ? null : t('Enter a valid email address.', 'सही ईमेल पता लिखें।');
                      },
                    ),
                    const SizedBox(height: 16),
                    DropdownButtonFormField<String>(
                      initialValue: _gender, isExpanded: true,
                      decoration: field(t('Gender (optional)', 'लिंग (वैकल्पिक)'), Icons.person_pin_outlined),
                      items: [
                        for (final entry in _genders.entries)
                          DropdownMenuItem(value: entry.key, child: Text(
                            t(entry.value, const {
                              'male': 'पुरुष', 'female': 'महिला', 'other': 'अन्य',
                              'prefer_not_to_say': 'बताना नहीं चाहते',
                            }[entry.key]!), maxLines: 1, overflow: TextOverflow.ellipsis,
                          )),
                      ],
                      onChanged: _saving ? null : (value) => setState(() => _gender = value),
                    ),
                    const SizedBox(height: 16),
                    CustomerPanel(child: Row(children: [
                      const CustomerIcon(Icons.phone_android_rounded),
                      const SizedBox(width: 12),
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(t('Registered phone number', 'रजिस्टर्ड फ़ोन नंबर'), style: CustomerUi.detail),
                        Text(phone, style: CustomerUi.title),
                        const SizedBox(height: 4),
                        Text(t('Changing this number requires OTP verification.',
                            'नंबर बदलने के लिए OTP सत्यापन ज़रूरी है।'), style: CustomerUi.detail),
                      ])),
                    ])),
                    const SizedBox(height: 20),
                    save,
                  ]),
                ),
              ),
        )),
      ),
    );
  }
}
