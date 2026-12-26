import 'dart:io';
import 'package:airway/core/network/auth_api.dart';
import 'package:flutter/material.dart';
import 'package:airway/features/worker/presentation/worker_ui.dart';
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
  late final TextEditingController _upi;
  File? _photo;
  bool _saving = false;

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
    _upi = TextEditingController(text: p.upiId ?? '');
  }

  @override
  void dispose() {
    for (final c in [_name, _experience, _bio, _qualification, _equipment, _address, _landmark, _upi]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _choosePhoto() async {
    final picked = await ImagePicker().pickImage(source: ImageSource.gallery, imageQuality: 82, maxWidth: 1200);
    if (picked != null && mounted) setState(() => _photo = File(picked.path));
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate() || _saving) return;
    setState(() => _saving = true);
    try {
      await WorkerApi.updateMyProfile({
        'name': _name.text.trim(),
        'experience_years': int.parse(_experience.text.trim()),
        'bio': _bio.text.trim(),
        'qualification': _qualification.text.trim(),
        'equipment_details': _equipment.text.trim(),
        'residential_address': _address.text.trim(),
        'landmark': _landmark.text.trim(),
        'upi_id': _upi.text.trim(),
      });
      if (_photo != null) {
        await WorkerAppApi.uploadIdDocument(docType: 'photo', file: _photo!);
      }
      if (!mounted) return;
      Navigator.pop(context, true);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_photo == null
            ? 'Profile updated successfully.'
            : 'Profile updated. Your new photo is waiting for admin verification; the current approved photo remains active.'),
        duration: const Duration(seconds: 5),
      ));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AirwayText.tr('Could not save profile: $e', 'प्रोफ़ाइल सेव नहीं हो सकी: $e'))));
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
    final ImageProvider? avatar = image != null ? FileImage(image)
        : previous.isEmpty ? null : NetworkImage(Uri.parse(AuthApi.baseUrl).resolve(previous).toString());
    return WorkerPage(
      appBar: AppBar(title: Text(t('Edit profile', 'प्रोफ़ाइल संपादित करें'))),
      bottomNavigationBar: WorkerActionBar(child: FilledButton.icon(
        onPressed: _saving ? null : _save,
        icon: const Icon(Icons.check_rounded),
        label: Text(_saving ? t('Saving…', 'सहेज रहे हैं…') : t('Save changes', 'बदलाव सहेजें')),
      )),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 18),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          children: [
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
                t('Service areas are managed separately.', 'सेवा क्षेत्र अलग से तय होते हैं।')),
            _field(t('Address', 'पता'), _address, lines: 2),
            _field(t('Landmark', 'पहचान स्थल'), _landmark),
            const SizedBox(height: 8),
            WorkerIntro(Icons.account_balance_outlined, t('Payout account', 'भुगतान खाता'),
                t('Check the UPI ID before saving.', 'सहेजने से पहले UPI ID जाँचें।')),
            _field(t('UPI ID for payout', 'भुगतान UPI ID'), _upi),
          ],
        ),
      ),
    );
  }
}
