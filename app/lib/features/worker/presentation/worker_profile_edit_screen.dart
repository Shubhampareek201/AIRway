import 'package:airway/core/network/platform_io.dart';
import 'package:airway/core/network/auth_api.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:airway/features/worker/presentation/worker_ui.dart';
import 'package:airway/features/worker/presentation/widgets/worker_payout_account.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:image_picker/image_picker.dart';
import 'package:airway/features/worker/data/worker_api.dart';
import 'package:airway/features/worker/data/worker_app_api.dart';
import 'package:airway/features/worker/data/worker_models.dart';

class WorkerProfileEditScreen extends StatefulWidget {
  final WorkerProfile profile;
  const WorkerProfileEditScreen({super.key, required this.profile});

  @override
  State<WorkerProfileEditScreen> createState() => _WorkerProfileEditScreenState();
}

class _WorkerProfileEditScreenState extends State<WorkerProfileEditScreen> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _experience;
  late final TextEditingController _bio;
  late final TextEditingController _qualification;
  late final TextEditingController _equipment;
  late final TextEditingController _address;
  late final TextEditingController _landmark;
  WorkerBank? _bank;
  File? _photo;
  bool _saving = false;
  late List<String> _initial;
  List<String> get _values => [_name, _experience, _bio, _qualification, _equipment, _address, _landmark]
      .map((field) => field.text.trim()).followedBy([_bank?.verification ?? '']).toList();
  bool get _dirty => _photo != null || !listEquals(_values, _initial);

  @override
  void initState() {
    super.initState();
    final p = widget.profile;
    _name = TextEditingController(text: p.name ?? '');
    _experience = TextEditingController(text: (p.experienceYears ?? 0).toString());
    _bio = TextEditingController(text: p.bio ?? '');
    _qualification = TextEditingController(text: p.qualification ?? '');
    _equipment = TextEditingController(text: p.equipmentDetails ?? '');
    _address = TextEditingController(text: p.residentialAddress ?? '');
    _landmark = TextEditingController(text: p.landmark ?? '');
    _bank = p.bank;
    _initial = _values;
  }

  @override
  void dispose() {
    for (final c in [_name, _experience, _bio, _qualification, _equipment, _address, _landmark]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _choosePhoto() async {
    try {
      final picked = await ImagePicker().pickImage(source: ImageSource.gallery, imageQuality: 82, maxWidth: 1200);
      if (picked != null && mounted) setState(() => _photo = pickedFile(picked));
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(AirwayText.tr('Could not open the gallery. Try again.', 'गैलरी नहीं खुली। फिर कोशिश करें।')),
      ));
    }
  }

  Future<void> _save() async {
    if (_saving || !_dirty) return;
    final errors = _formKey.currentState!.validateGranularly();
    if (errors.isNotEmpty) {
      final first = errors.first;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && first.mounted) {
          Scrollable.ensureVisible(first.context, alignment: .2, duration: WorkerLook.motion(context));
        }
      });
      return;
    }
    FocusScope.of(context).unfocus();
    final t = AirwayText.tr;
    var detailsSaved = false;
    setState(() => _saving = true);
    try {
      if (!listEquals(_initial, _values)) {
        final saved = await WorkerApi.updateMyProfile({
          'name': _name.text.trim(),
          'experience_years': int.parse(_experience.text.trim()),
          'bio': _bio.text.trim(),
          'qualification': _qualification.text.trim(),
          'equipment_details': _equipment.text.trim(),
          'residential_address': _address.text.trim(),
          'landmark': _landmark.text.trim(),
          if (_bank?.verification != null) 'bank_verification': _bank!.verification,
        });
        if (!mounted) return;
        _bank = saved.bank;
        _initial = _values;
        detailsSaved = true;
      }
      if (_photo != null) {
        await WorkerAppApi.uploadIdDocument(docType: 'photo', file: _photo!);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_photo == null
            ? t('Profile updated.', 'प्रोफ़ाइल अपडेट हो गई।')
            : t('Photo sent for review. Your approved photo stays visible until approval.',
                'फ़ोटो जाँच के लिए भेजी गई। मंज़ूरी तक मौजूदा फ़ोटो दिखेगी।')),
      ));
      Navigator.pop(context, true);
    } on BankRequestError {
      if (mounted) {
        setState(() => _bank = widget.profile.bank);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(
          'Bank not saved. Verify it again before saving changes.',
          'बैंक सेव नहीं हुआ। बदलाव सहेजने से पहले फिर जाँचें।'))));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(detailsSaved
            ? t('Details saved. Retry the photo upload.', 'जानकारी सेव हुई। फ़ोटो दोबारा अपलोड करें।')
            : t('Could not save profile: $e', 'प्रोफ़ाइल सेव नहीं हो सकी: $e'))));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _field(String label, TextEditingController controller, {int lines = 1, TextInputType? keyboardType, String? Function(String?)? validator}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: TextFormField(
        controller: controller,
        enabled: !_saving,
        onChanged: (_) => setState(() {}),
        textInputAction: lines > 1 ? TextInputAction.newline
            : controller == _landmark ? TextInputAction.done : TextInputAction.next,
        maxLines: lines,
        keyboardType: keyboardType,
        validator: validator,
        decoration: InputDecoration(labelText: label, alignLabelWithHint: lines > 1),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final image = _photo;
    final t = AirwayText.tr;
    final previous = widget.profile.photoUrl?.trim() ?? '';
    final ImageProvider? avatar = image != null ? pickedImage(image)
        : previous.isEmpty ? null : NetworkImage(Uri.parse(AuthApi.baseUrl).resolve(previous).toString());
    return WorkerEditGuard(dirty: _dirty, saving: _saving, child: WorkerPage(
      appBar: AppBar(title: Text(t('Edit profile', 'प्रोफ़ाइल संपादित करें'))),
      bottomNavigationBar: WorkerActionBar(child: FilledButton.icon(
        onPressed: _saving || !_dirty ? null : _save,
        icon: const Icon(Icons.check_rounded),
        label: Text(_saving ? t('Saving…', 'सहेज रहे हैं…') : t('Save changes', 'बदलाव सहेजें')),
      )),
      body: Form(
        key: _formKey,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 18),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Card(child: ListTile(
              onTap: _saving ? null : _choosePhoto,
              contentPadding: const EdgeInsets.all(14),
              leading: CircleAvatar(
                radius: 27, backgroundColor: WorkerLook.soft, foregroundImage: avatar,
                onForegroundImageError: avatar == null ? null : (_, __) {},
                child: const Icon(Icons.person_outline_rounded, color: WorkerLook.green),
              ),
              title: Text(t('Change photo', 'फ़ोटो बदलें')),
              subtitle: Text(image == null ? t('Choose from your gallery', 'गैलरी से चुनें')
                  : t('Your new photo needs admin approval.', 'नई फ़ोटो को एडमिन की मंज़ूरी चाहिए।')),
              trailing: const Icon(Icons.photo_camera_outlined),
            )),
            if (image != null)
              Align(alignment: Alignment.centerRight, child: TextButton.icon(
                onPressed: _saving ? null : () => setState(() => _photo = null),
                icon: const Icon(Icons.undo_rounded),
                label: Text(t('Undo photo change', 'नई फ़ोटो हटाएँ')),
              )),
            const SizedBox(height: 10),
            WorkerIntro(Icons.badge_outlined, t('Work profile', 'वर्क प्रोफ़ाइल'),
                t('Your name, experience and equipment.', 'नाम, अनुभव और उपकरण।')),
            _field(t('Full name', 'पूरा नाम'), _name, validator: (v) =>
                v == null || v.trim().isEmpty ? t('Name is required', 'नाम ज़रूरी है') : null),
            _field(t('Experience (years)', 'अनुभव (वर्ष)'), _experience, keyboardType: TextInputType.number, validator: (v) {
              final n = int.tryParse(v ?? '');
              return n == null || n < 0 || n > 60 ? t('Enter 0 to 60 years', '0 से 60 वर्ष दर्ज करें') : null;
            }),
            _field(t('About your work', 'अपने काम के बारे में'), _bio, lines: 3),
            _field(t('Qualification', 'योग्यता'), _qualification),
            _field(t('Tools / equipment', 'औज़ार / उपकरण'), _equipment, lines: 2),
            const SizedBox(height: 8),
            WorkerIntro(Icons.home_outlined, t('Residential address', 'निवास का पता'),
                t('Editing this text keeps your 40 km radius unchanged. Use Manage work location to move your pin.', 'पता लिखने से 40 किमी का क्षेत्र नहीं बदलेगा। पिन के लिए प्रोफ़ाइल में काम की लोकेशन बदलें।')),
            _field(t('Address', 'पता'), _address, lines: 2),
            _field(t('Landmark', 'पहचान स्थल'), _landmark),
            const SizedBox(height: 8),
            WorkerPayoutAccount(
              bank: _bank, enabled: !_saving, draft: true,
              hint: _bank?.verification == null ? null
                  : t('Save changes to update your payout account.', 'भुगतान खाता बदलने के लिए बदलाव सहेजें।'),
              onApply: (value) async {
                if (mounted) setState(() => _bank = value);
              },
            ),
          ]),
        ),
      ),
    ));
  }
}
