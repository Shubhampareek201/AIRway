import 'package:airway/core/network/platform_io.dart';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:airway/core/network/auth_api.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:airway/features/location/presentation/location_selection_screen.dart';
import 'package:airway/features/location/presentation/location_widgets.dart' show ServicePin;
import 'package:image_picker/image_picker.dart';

import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/core/widgets/customer_ui.dart';
import 'package:airway/features/account/presentation/help_support_screen.dart';
import 'package:airway/features/catalog/data/catalog_models.dart';
import 'package:airway/features/location/data/location_api.dart';
import 'package:airway/features/worker/data/worker_app_api.dart';
import 'package:airway/features/worker/data/worker_models.dart' show WorkerBank;
import 'widgets/application_fields.dart';
import 'widgets/worker_payout_account.dart';
import 'worker_ui.dart';

part 'worker_application_steps.dart';

enum WorkerApplicationStep { photo, services, base, schedule, idDocument, review }

class WorkerApplicationScreen extends StatefulWidget {
  const WorkerApplicationScreen({super.key});

  @override
  State<WorkerApplicationScreen> createState() => _WorkerApplicationScreenState();
}

class _WorkerApplicationScreenState extends State<WorkerApplicationScreen> {
  static const _steps = WorkerApplicationStep.values;
  final _scroll = ScrollController();
  final _anchors = <String, GlobalKey>{};
  final _errors = <String, String>{};
  final _inputs = {
    for (final key in ['name', 'email', 'address', 'landmark', 'qualification',
      'equipment', 'bio', 'referral']) key: TextEditingController(),
  };
  final _selected = <int>{};
  final _skills = <int, Set<String>>{};
  final _hours = <int, Map<String, String>>{};
  final _previousHours = <int, Map<String, String>>{};

  WorkerApplicationStep _step = WorkerApplicationStep.photo;
  WorkerApplicationInfo _info = const WorkerApplicationInfo();
  List<Service> _services = [];
  String? _gender;
  WorkerBank? _bank;
  String _idType = 'aadhaar';
  String _ownReferral = '';
  File? _photo, _id;
  double? _latitude, _longitude;
  String? _baseArea, _lastMapAddress;
  String? _fatal, _message;
  bool _loading = true;
  bool _saving = false;
  bool _uploading = false;
  bool _locating = false;
  int _locationVersion = 0;
  bool _picking = false;
  bool _editing = false;
  bool _replacing = false;
  bool _dirty = false;
  bool _submitted = false;
  bool _prefilled = false;
  bool _catalogueReady = false;
  bool _backDialog = false;
  static const _draftStorage = FlutterSecureStorage();
  String? _draftKey;
  bool _draftRead = false;
  bool _draftSaving = false;
  bool _draftRestored = false;

  String _value(String key) => _inputs[key]!.text.trim();
  GlobalKey _anchor(String key) => _anchors.putIfAbsent(key, () => GlobalKey());
  bool get _busy => _saving || _picking || _locating || _draftSaving;
  bool get _existing => _info.status != null;
  bool get _documentOnly => _existing && (_info.incomplete || _replacing);
  bool get _statusOnly => _existing && !_documentOnly;
  bool get _atReview => _step == WorkerApplicationStep.review;
  bool get _atStart => _step == WorkerApplicationStep.photo || _documentOnly;
  String get _idLabel => _idType == 'aadhaar' ? AirwayText.tr('Aadhaar', 'आधार')
      : AirwayText.tr('Other government ID', 'अन्य सरकारी पहचान पत्र');

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _scroll.dispose();
    for (final controller in _inputs.values) {
      controller.dispose();
    }
    super.dispose();
  }

  void _support() {
    Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => const HelpSupportScreen()));
  }

  void _replaceId() {
    if (!_info.canReplaceId) return;
    _replacing = true;
    _idType = _info.idType!;
    _move(WorkerApplicationStep.idDocument);
  }

  void _change(VoidCallback update) {
    setState(() {
      _dirty = true;
      _message = null;
      update();
    });
  }

  Future<void> _load() async {
    final t = AirwayText.tr;
    setState(() { _loading = true; _fatal = null; });
    try {
      final account = await WorkerAppApi.getUserInfo();
      final info = await WorkerApplicationInfo.read(account);
      if (!mounted) return;
      final accountId = int.tryParse('${account['id']}');
      _draftKey = accountId != null && accountId > 0
          ? 'airway_worker_draft_v1_${Uri.encodeComponent(AuthApi.baseUrl)}_$accountId'
          : null;
      if (!info.documentsKnown) {
        setState(() => _fatal = t('Could not check your uploads. Retry to see the latest status.',
            'अपलोड की स्थिति नहीं मिली। फिर कोशिश करें।'));
        return;
      }
      if (info.status != null) {
        await _clearDraft();
        if (!mounted) return;
        setState(() {
          _info = info;
          _editing = false;
          _replacing = false;
          _message = null;
          _errors.clear();
          if (info.needsPhoto) {
            _step = WorkerApplicationStep.photo;
          } else if (info.needsId) {
            _step = WorkerApplicationStep.idDocument;
          }
          if (_id == null) _idType = info.idType == 'id' ? 'id' : 'aadhaar';
          if (!info.incomplete) {
            _photo = null;
            _id = null;
            _dirty = false;
          }
        });
        return;
      }
      if (_existing) {
        setState(() => _fatal = t('Your application status changed. Close this page and open it again.',
            'आवेदन की स्थिति बदल गई। पेज बंद करके फिर खोलें।'));
        return;
      }
      if (!_prefilled) {
        _inputs['name']!.text = account['name']?.toString() ?? '';
        _inputs['email']!.text = account['email']?.toString() ?? '';
        _ownReferral = account['referral_code']?.toString().toUpperCase() ?? '';
        final gender = account['gender']?.toString();
        if (const ['male', 'female', 'other'].contains(gender)) _gender = gender;
        _prefilled = true;
      }
      if (!_catalogueReady) {
        final services = await WorkerAppApi.fetchServicesForWorkerApplication();
        if (!mounted) return;
        _services = services;
        _catalogueReady = services.isNotEmpty;
        if (!_catalogueReady) {
          _fatal = t('There are no active services available. Try again or contact AIRway support.',
              'अभी सक्रिय सेवाएँ उपलब्ध नहीं हैं। फिर कोशिश करें या AIRway से संपर्क करें।');
        }
      }
      if (_catalogueReady && !_draftRead) await _restoreDraft();
    } catch (_) {
      if (mounted) setState(() => _fatal = t('Check your connection and try again. Your entries on this page are kept.',
          'कनेक्शन जाँचकर फिर कोशिश करें। इस पेज पर भरी जानकारी बनी रहेगी।'));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  // Drafts are explicitly saved on this device, encrypted and scoped to the
  // authenticated account + API origin. They are never submitted automatically.
  // Do not retain ID/profile photos, bank verification tokens or file paths.
  Future<void> _restoreDraft() async {
    _draftRead = true;
    final key = _draftKey;
    if (key == null || _existing) return;
    try {
      final raw = await _draftStorage.read(key: key);
      if (!mounted || raw == null) return;
      final draft = jsonDecode(raw);
      if (draft is! Map || draft['version'] != 1) return;
      final inputs = draft['inputs'];
      final validIds = _services.map((service) => service.id).toSet();
      final ids = (draft['services'] is List ? draft['services'] as List : const [])
          .whereType<int>().where(validIds.contains).toSet();
      final skills = <int, Set<String>>{};
      final rawSkills = draft['skills'];
      if (rawSkills is Map) {
        for (final entry in rawSkills.entries) {
          final id = int.tryParse(entry.key.toString());
          if (id != null && ids.contains(id) && entry.value is List) {
            skills[id] = (entry.value as List).whereType<String>().toSet();
          }
        }
      }
      final hours = <int, Map<String, String>>{};
      final rawHours = draft['hours'];
      bool validTime(dynamic value) => value is String &&
          RegExp(r'^(?:[01][0-9]|2[0-3]):[0-5][0-9]$').hasMatch(value);
      if (rawHours is Map) {
        for (final entry in rawHours.entries) {
          final day = int.tryParse(entry.key.toString());
          final slot = entry.value;
          if (day != null && day >= 0 && day <= 6 && slot is Map &&
              validTime(slot['start']) && validTime(slot['end'])) {
            hours[day] = {'start': slot['start'] as String, 'end': slot['end'] as String};
          }
        }
      }
      final latitude = double.tryParse('${draft['latitude']}');
      final longitude = double.tryParse('${draft['longitude']}');
      final gender = draft['gender'];
      setState(() {
        if (inputs is Map) {
          for (final key in _inputs.keys) {
            if (inputs[key] is String) _inputs[key]!.text = inputs[key] as String;
          }
        }
        _selected..clear()..addAll(ids);
        _skills..clear()..addAll(skills);
        _hours..clear()..addAll(hours);
        if (gender is String && const ['male', 'female', 'other'].contains(gender)) {
          _gender = gender;
        }
        if (latitude != null && latitude.isFinite && latitude >= -90 && latitude <= 90 &&
            longitude != null && longitude.isFinite && longitude >= -180 && longitude <= 180) {
          _latitude = latitude;
          _longitude = longitude;
        }
        _idType = draft['id_type'] == 'id' ? 'id' : 'aadhaar';
        // Resume with existing required-photo validation; all saved form fields
        // are prefilled and the user can review them normally.
        _step = WorkerApplicationStep.photo;
        _dirty = true;
        _draftRestored = true;
      });
    } catch (_) {
      // A storage failure must not prevent a fresh application.
      if (mounted) setState(() => _message = AirwayText.tr(
        'Could not restore the draft. You can continue with a new application.',
        'ड्राफ़्ट नहीं खुला। नया आवेदन जारी रख सकते हैं।'));
    }
  }

  Future<void> _clearDraft() async {
    final key = _draftKey;
    if (key == null) return;
    try {
      await _draftStorage.delete(key: key);
    } catch (_) {
      // Server status always takes precedence over an older local draft.
    }
  }

  Future<void> _saveDraftAndExit() async {
    final key = _draftKey;
    if (_busy || _existing || _loading || key == null) return;
    final t = AirwayText.tr;
    FocusScope.of(context).unfocus();
    setState(() => _draftSaving = true);
    try {
      await _draftStorage.write(key: key, value: jsonEncode({
        'version': 1,
        'inputs': {for (final entry in _inputs.entries) entry.key: entry.value.text},
        'gender': _gender,
        'services': _selected.toList(),
        'skills': {for (final entry in _skills.entries) '${entry.key}': entry.value.toList()},
        'hours': {for (final entry in _hours.entries) '${entry.key}': entry.value},
        'latitude': _latitude,
        'longitude': _longitude,
        'id_type': _idType,
      }));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(
        'Draft saved on this device. Open your application to resume.',
        'ड्राफ़्ट इस डिवाइस पर सेव है। जारी रखने के लिए आवेदन खोलें।'))));
      Navigator.of(context).pop(_submitted);
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t(
        'Could not save your draft. Your entries are still here.',
        'ड्राफ़्ट सेव नहीं हुआ। आपकी भरी जानकारी अभी यहीं है।'))));
    } finally {
      if (mounted) setState(() => _draftSaving = false);
    }
  }

  void _move(WorkerApplicationStep step, {bool editing = false}) {
    FocusScope.of(context).unfocus();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      _step = step;
      _editing = editing;
      _errors.clear();
      _message = null;
    });
  }

  Future<void> _back() async {
    if (_saving || _picking || _backDialog || _draftSaving) return;
    if (_locating) {
      _locationVersion++;
      setState(() => _locating = false);
    }
    final t = AirwayText.tr;
    if (_replacing) {
      setState(() { _replacing = false; _id = null; _dirty = false; });
      return;
    }
    if (!_statusOnly && _fatal == null && !_loading) {
      if (_editing) {
        _move(WorkerApplicationStep.review);
        return;
      }
      if (!_atStart) {
        _move(_steps[_step.index - 1]);
        return;
      }
    }
    if (_dirty && !_statusOnly) {
      _backDialog = true;
      final choice = await showDialog<String>(context: context, builder: (dialog) => AlertDialog(
        scrollable: true,
        title: Text(t('Leave this application?', 'आवेदन से बाहर जाएँ?')),
        content: Text(_existing
            ? t('Your profile is saved. You will need to choose the photo again.',
                'प्रोफ़ाइल सेव है। फ़ोटो फिर से चुननी होगी।')
            : _draftKey != null
                ? t('Save your form on this device and finish later. Photos and bank verification must be added again.',
                    'फ़ॉर्म इस डिवाइस पर सेव करें और बाद में पूरा करें। फ़ोटो और बैंक सत्यापन फिर जोड़ना होगा।')
                : t('Details you have not submitted will be lost.', 'जो जानकारी जमा नहीं हुई है वह हट जाएगी।')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, 'keep'), child: Text(t('Keep editing', 'जारी रखें'))),
          TextButton(onPressed: () => Navigator.pop(dialog, 'discard'),
              child: Text(_existing ? t('Leave', 'बाहर जाएँ') : t('Discard', 'हटाएँ'))),
          if (!_existing && _draftKey != null)
            FilledButton(onPressed: () => Navigator.pop(dialog, 'save'), child: Text(t('Save & exit', 'सेव करके बाहर जाएँ'))),
        ],
      ));
      _backDialog = false;
      if (!mounted || choice == null || choice == 'keep') return;
      if (choice == 'save') {
        await _saveDraftAndExit();
        return;
      }
      if (!_existing) await _clearDraft();
    }
    if (mounted) Navigator.of(context).pop(_submitted);
  }

  void _showErrors(Map<String, String> errors) {
    FocusScope.of(context).unfocus();
    setState(() { _errors..clear()..addAll(errors); });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || errors.isEmpty) return;
      final target = _anchors[errors.keys.first]?.currentContext;
      if (target == null) return;
      Scrollable.ensureVisible(target, alignment: 0,
        curve: Curves.easeOutCubic, duration: CustomerUi.motion(context, 260));
    });
  }

  Map<String, String> _validate(WorkerApplicationStep step) {
    final t = AirwayText.tr;
    final errors = <String, String>{};
    switch (step) {
      case WorkerApplicationStep.photo:
        if (_photo == null) errors['photo'] = t('Take a clear profile photo.', 'साफ़ प्रोफ़ाइल फ़ोटो लें।');
        if (_existing) break;
        if (_value('name').isEmpty) errors['name'] = t('Enter your full name.', 'पूरा नाम लिखें।');
        if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(_value('email'))) {
          errors['email'] = t('Enter a valid email address.', 'सही ईमेल पता लिखें।');
        }
        if (_gender == null) errors['gender'] = t('Choose a gender.', 'लिंग चुनें।');
        break;
      case WorkerApplicationStep.services:
        if (_selected.isEmpty) errors['services'] = t('Choose at least one service.', 'कम से कम एक सेवा चुनें।');
        break;
      case WorkerApplicationStep.base:
        if (_value('address').isEmpty) errors['address'] = t('Enter your home address.', 'अपने घर का पता लिखें।');
        if (_latitude == null || _longitude == null) errors['pin'] = t('Pin your main address on the map.', 'मैप पर अपना मुख्य पता चुनें।');
        break;
      case WorkerApplicationStep.schedule:
        if (_hours.isEmpty) errors['schedule'] = t('Choose at least one working day.', 'कम से कम एक दिन चुनें।');
        for (final day in _hours.keys.toList()..sort()) {
          final slot = _hours[day]!;
          if (slot['start']!.compareTo(slot['end']!) >= 0) {
            errors['schedule'] = t('${WorkerWeek.weekday(day)} must end after the start time.',
                '${WorkerWeek.weekday(day)} को समाप्ति समय शुरू होने के बाद होना चाहिए।');
            break;
          }
        }
        break;
      case WorkerApplicationStep.idDocument:
        if (_id == null) errors['id'] = t('Choose a clear photo of your ID.', 'पहचान पत्र की साफ़ फ़ोटो चुनें।');
        break;
      case WorkerApplicationStep.review:
        if (_ownReferral.isNotEmpty && _value('referral').toUpperCase() == _ownReferral) {
          errors['referral'] = t('Use another worker’s code or leave blank.', 'दूसरे वर्कर का कोड डालें या खाली छोड़ें।');
        }
        break;
    }
    return errors;
  }

  void _continue() {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    final check = _atReview ? _steps : [_step];
    for (final step in check) {
      final errors = _validate(step);
      if (errors.isNotEmpty) {
        if (_step != step) _move(step, editing: _atReview);
        _showErrors(errors);
        return;
      }
    }
    if (_atReview || _documentOnly) {
      _submit();
    } else {
      _move(_editing ? WorkerApplicationStep.review : _steps[_step.index + 1]);
    }
  }
  Future<void> _pick({required bool profile, required ImageSource source}) async {
    if (_busy) return;
    final t = AirwayText.tr;
    final field = profile ? 'photo' : 'id';
    setState(() => _picking = true);
    try {
      final picked = await ImagePicker().pickImage(
        source: source, imageQuality: 85, maxWidth: profile ? 900 : 2000,
        maxHeight: profile ? 900 : 2000, requestFullMetadata: false,
      );
      if (!mounted || picked == null) return;
      final length = await picked.length();
      if (!mounted) return;
      if (length <= 0 || length > 5 * 1024 * 1024) {
        _showErrors({field: t('Choose a valid image up to 5 MB.', '5 MB तक की सही फ़ोटो चुनें।')});
        return;
      }
      _change(() {
        if (profile) {
          _photo = pickedFile(picked);
        } else {
          _id = pickedFile(picked);
        }
        _errors.remove(field);
      });
    } catch (_) {
      if (mounted) _showErrors({field: t('Could not open the photo. Check permissions and try again.',
          'फ़ोटो नहीं खुली। अनुमति जाँचें और फिर कोशिश करें।')});
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _locate() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    final pin = await Navigator.push<ServicePin>(
      context,
      MaterialPageRoute(builder: (_) => LocationSelectionScreen(
        pinOnly: true,
        initialLocation: _latitude == null ? null : LatLng(_latitude!, _longitude!),
        initialAddress: _value('address'),
      )),
    );
    if (!mounted || pin == null) return;
    final version = ++_locationVersion;
    setState(() {
      _dirty = true;
      _locating = true;
      _latitude = pin.point.latitude;
      _longitude = pin.point.longitude;
      _baseArea = null;
      _errors.remove('pin');
      if (pin.address.trim().isNotEmpty &&
          (_value('address').isEmpty || _value('address') == _lastMapAddress)) {
        _inputs['address']!.text = pin.address.trim();
      }
      _lastMapAddress = pin.address.trim();
      if (_value('address').isNotEmpty) _errors.remove('address');
    });
    try {
      final result = await LocationApi.coverage(_latitude!, _longitude!);
      if (!mounted || version != _locationVersion) return;
      _baseArea = result['zone_name']?.toString();
    } catch (_) {
      // The label is optional. Eligibility always uses the registered coordinates.
    } finally {
      if (mounted && version == _locationVersion) setState(() => _locating = false);
    }
  }

  String _timeText(String value) {
    final parts = value.split(':');
    final hour = int.parse(parts[0]);
    final minute = int.parse(parts[1]);
    final time = TimeOfDay(hour: hour, minute: minute);
    return time.format(context);
  }

  Future<void> _pickScheduleTime(int weekday, String key) async {
    final current = _hours[weekday]!;
    final parts = current[key]!.split(':');
    final initial = TimeOfDay(hour: int.parse(parts[0]), minute: int.parse(parts[1]));
    final picked = await showTimePicker(context: context, initialTime: initial);
    if (picked == null || !mounted) return;
    final value = '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
    _change(() {
      current[key] = value;
      _errors.remove('schedule');
    });
  }

  Future<void> _submit() async {
    if (_saving || _statusOnly) return;
    final t = AirwayText.tr;
    final resume = _documentOnly;
    final photoOnly = resume && _info.needsPhoto;
    setState(() { _saving = true; _uploading = resume; _message = null; });
    try {
      if (!resume) {
        await WorkerAppApi.submitWorkerApplication(
          serviceIds: _selected.toList(),
          serviceCapabilities: {for (final id in _selected) id: _skills[id]?.toList() ?? <String>[]},
          name: _value('name'), email: _value('email'),
          gender: _gender!, residentialAddress: _value('address'), landmark: _value('landmark'),
          latitude: _latitude, longitude: _longitude, qualification: _value('qualification'),
          equipmentDetails: _value('equipment'), bio: _value('bio'), bankVerification: _bank?.verification,
          schedule: _hours, profilePhoto: _photo, referralCode: _value('referral'),
        );
        await _clearDraft();
        if (!mounted) return;
        // The first write has committed. Never resend an application to retry its ID.
        setState(() {
          _info = const WorkerApplicationInfo(status: 'pending', photoStatus: 'pending');
          _uploading = true;
          _photo = null;
          _step = WorkerApplicationStep.idDocument;
        });
      }
      await WorkerAppApi.uploadIdDocument(
        docType: photoOnly ? 'photo' : _idType, file: photoOnly ? _photo! : _id!,
      );
      if (!mounted) return;
      setState(() {
        _submitted = true;
        _dirty = false;
        _photo = null;
        _id = null;
        _replacing = false;
      });
      await _load();
    } on WorkerApplicationError catch (e) {
      if (!mounted) return;
      if (!_uploading && e.status == 400 && _fieldFailure(e.field)) return;
      if (e.status == 401) {
        setState(() => _message = t('Sign in again to continue.', 'जारी रखने के लिए फिर लॉगिन करें।'));
        return;
      }
      if (_uploading && e.field == 'file') {
        _showErrors({photoOnly ? 'photo' : 'id': t('Choose a readable image up to 5 MB and try again.',
            '5 MB तक की साफ़ फ़ोटो चुनकर फिर कोशिश करें।')});
        return;
      }
      await _reconcile();
    } catch (_) {
      if (mounted) await _reconcile();
    } finally {
      if (mounted) setState(() { _saving = false; _uploading = false; });
    }
  }

  // A timeout or conflict can occur after the server has accepted a write.
  // Re-read the authoritative state before offering another action.
  Future<void> _reconcile() async {
    final t = AirwayText.tr;
    await _load();
    if (!mounted || _fatal != null) return;
    if (_statusOnly && _info.canReplaceId && _uploading) {
      setState(() => _message = t('An ID is on file. We could not confirm the latest upload.',
          'पहचान पत्र मौजूद है। नए अपलोड की पुष्टि नहीं हुई।'));
    } else if (!_statusOnly) {
      setState(() => _message = _existing
          ? t('Your details are saved. Check the image and retry the upload.',
              'जानकारी सेव है। फ़ोटो जाँचकर फिर अपलोड करें।')
          : t('Submission could not be confirmed. Review your entries and try again.',
              'आवेदन जमा होने की पुष्टि नहीं हुई। जानकारी जाँचकर फिर कोशिश करें।'));
    }
  }

  bool _fieldFailure(String? field) {
    final t = AirwayText.tr;
    final problem = switch (field) {
      'profile_photo' => (WorkerApplicationStep.photo, 'photo', t('Take another clear photo.', 'फिर से साफ़ फ़ोटो लें।')),
      'name' || 'email' || 'gender' => (WorkerApplicationStep.photo, field!, t('Check this detail.', 'जानकारी जाँचें।')),
      'residential_address' => (WorkerApplicationStep.base, 'address',
          t('Check your address and location.', 'पता और लोकेशन जाँचें।')),
      'services' || 'service_capabilities' => (WorkerApplicationStep.services, 'services',
          t('Check your selected services and skills.', 'चुनी हुई सेवाएँ और कौशल जाँचें।')),
      'location' => (WorkerApplicationStep.base, 'pin', t('Check your map pin.', 'मैप पिन जाँचें।')),
      'schedule' => (WorkerApplicationStep.schedule, 'schedule', t('Check your working hours.', 'काम का समय जाँचें।')),
      'bank_verification' => (WorkerApplicationStep.idDocument, 'bank',
          t('Verify the bank again or choose Add later.', 'बैंक फिर जाँचें या बाद में जोड़ें।')),
      'referral_code' => (WorkerApplicationStep.review, 'referral',
          t('This code could not be applied. Check it or leave the field blank.',
              'यह कोड लागू नहीं हुआ। जाँचें या खाली छोड़ें।')),
      _ => null,
    };
    if (problem == null) return false;
    _move(problem.$1, editing: problem.$1 != WorkerApplicationStep.review);
    _showErrors({problem.$2: problem.$3});
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final inline = MediaQuery.sizeOf(context).height < 490 ||
        MediaQuery.viewInsetsOf(context).bottom > 0 ||
        MediaQuery.textScalerOf(context).scale(14) > 21;
    final content = _loading || _saving || _draftSaving
        ? ApplicationWait(
            label: _draftSaving ? t('Saving draft on this device…', 'इस डिवाइस पर ड्राफ़्ट सेव हो रहा है…')
                : _loading ? t('Checking your application…', 'आवेदन की जाँच हो रही है…')
                : _uploading ? t('Uploading your photo…', 'फ़ोटो अपलोड हो रही है…')
                    : t('Saving your application…', 'आवेदन सेव हो रहा है…'))
        : _fatal != null
            ? ListView(children: [CustomerMessage(
                icon: Icons.cloud_off_outlined, title: t('Application unavailable', 'आवेदन उपलब्ध नहीं है'),
                detail: _fatal!, action: t('Retry', 'फिर कोशिश करें'), onPressed: _load,
              )])
            : _statusOnly ? this._statusView() : _form(inline);
    return PopScope<Object?>(
      canPop: false,
      onPopInvokedWithResult: (popped, _) { if (!popped) _back(); },
      child: WorkerPage(
        appBar: CustomerUi.bar(
          _statusOnly ? t('Application status', 'आवेदन की स्थिति')
              : t('Become a Worker', 'वर्कर बनें'),
          leading: BackButton(onPressed: _back),
          actions: [
            if (_existing && !_loading && !_busy && !_dirty)
              IconButton(tooltip: t('Refresh status', 'स्थिति अपडेट करें'),
                  onPressed: _load, icon: const Icon(Icons.refresh_rounded, size: 21)),
          ],
        ),
        body: content,
      ),
    );
  }

  Widget _form(bool inline) {
    final t = AirwayText.tr;
    final last = _atReview || _documentOnly;
    final button = _documentOnly
        ? _info.needsPhoto ? t('Upload profile photo', 'प्रोफ़ाइल फ़ोटो अपलोड करें')
            : _replacing ? t('Replace ID', 'पहचान पत्र बदलें') : t('Submit ID', 'पहचान पत्र भेजें')
        : _atReview ? t('Submit application', 'आवेदन जमा करें')
        : _editing ? t('Back to review', 'समीक्षा पर लौटें')
        : switch (_step) {
            WorkerApplicationStep.photo => t('Choose services', 'सेवाएँ चुनें'),
            WorkerApplicationStep.services => t('Set main address', 'मुख्य पता चुनें'),
            WorkerApplicationStep.base => t('Set weekly hours', 'समय चुनें'),
            WorkerApplicationStep.schedule => t('Add ID document', 'पहचान पत्र जोड़ें'),
            _ => t('Review application', 'आवेदन जाँचें'),
          };
    final controls = Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      decoration: const BoxDecoration(color: Colors.white, border: Border(top: BorderSide(color: CustomerUi.line))),
      child: Row(children: [
        if (!_atStart && !_editing) ...[
          IconButton.outlined(tooltip: t('Previous step', 'पिछला चरण'), onPressed: _busy ? null : _back,
              icon: const Icon(Icons.arrow_back_rounded, size: 19)),
          const SizedBox(width: 10),
        ],
        Expanded(child: FilledButton.icon(
          onPressed: _busy ? null : _continue, style: CustomerUi.primary,
          icon: Icon(last ? Icons.check_rounded : Icons.arrow_forward_rounded, size: 18),
          label: Text(button, textAlign: TextAlign.center),
        )),
      ]),
    );
    final header = ApplicationProgress(
      index: _step.index, count: _steps.length, title: this._title, hint: this._hint, icon: this._icon,
      resume: _documentOnly, editing: _editing,
    );
    return Column(children: [
      if (!inline) header,
      Expanded(key: const ValueKey('application-body'), child: SingleChildScrollView(
        controller: _scroll, keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (inline) header,
          Padding(key: const ValueKey('application-fields'),
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
            child: TweenAnimationBuilder<double>(
              key: ValueKey(_step), tween: Tween<double>(begin: 0, end: 1),
              duration: CustomerUi.motion(context, 220), curve: Curves.easeOutCubic,
              builder: (_, value, child) => Opacity(opacity: value,
                  child: Transform.translate(offset: Offset(0, 10 * (1 - value)), child: child)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (_message != null) ApplicationNote(_message!, warning: true),
                if (!_existing && _draftRestored) ...[
                  ApplicationNote(t('Draft restored. Review your details and take your photos again. Bank verification was not stored.',
                      'ड्राफ़्ट वापस मिल गया। जानकारी जाँचें और फिर फ़ोटो लें। बैंक सत्यापन सेव नहीं किया गया था।')),
                  const SizedBox(height: 8),
                ],
                if (!_existing && _draftKey != null)
                  Align(alignment: Alignment.centerRight, child: TextButton.icon(
                    onPressed: _busy ? null : _saveDraftAndExit,
                    icon: const Icon(Icons.save_outlined, size: 18),
                    label: Text(_draftSaving ? t('Saving draft…', 'ड्राफ़्ट सेव हो रहा है…')
                        : t('Save & exit', 'सेव करके बाहर जाएँ')),
                  )),
                ...(switch (_step) {
                  WorkerApplicationStep.photo => this._profileFields(),
                  WorkerApplicationStep.services => this._serviceFields(),
                  WorkerApplicationStep.base => this._areaFields(),
                  WorkerApplicationStep.schedule => this._scheduleFields(),
                  WorkerApplicationStep.idDocument => this._idFields(),
                  WorkerApplicationStep.review => this._reviewFields(),
                }),
              ]),
            ),
          ),
          if (inline) controls,
        ]),
      )),
      if (!inline) controls,
    ]);
  }
}
