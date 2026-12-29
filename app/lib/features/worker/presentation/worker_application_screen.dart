import 'dart:io';

import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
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

enum WorkerApplicationStep { photo, services, zones, schedule, idDocument, review }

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
      'equipment', 'bio', 'referral', 'zoneSearch']) key: TextEditingController(),
  };
  final _selected = <int>{};
  final _skills = <int, Set<String>>{};
  final _areas = <int>{};
  final _hours = <int, Map<String, String>>{};
  final _previousHours = <int, Map<String, String>>{};

  WorkerApplicationStep _step = WorkerApplicationStep.photo;
  WorkerApplicationInfo _info = const WorkerApplicationInfo();
  List<Service> _services = [];
  List<Map<String, dynamic>> _zones = [];
  String? _gender;
  WorkerBank? _bank;
  String _idType = 'aadhaar';
  String _ownReferral = '';
  File? _photo, _id;
  double? _latitude, _longitude;
  int? _suggested;
  String? _locationMessage;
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

  String _value(String key) => _inputs[key]!.text.trim();
  GlobalKey _anchor(String key) => _anchors.putIfAbsent(key, () => GlobalKey());
  bool get _busy => _saving || _picking || _locating;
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

  void _refreshFields() => setState(() {});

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
      if (!info.documentsKnown) {
        setState(() => _fatal = t('Could not check your uploads. Retry to see the latest status.',
            'अपलोड की स्थिति नहीं मिली। फिर कोशिश करें।'));
        return;
      }
      if (info.status != null) {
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
        final zones = await WorkerAppApi.fetchZones();
        if (!mounted) return;
        _services = services;
        _zones = zones.whereType<Map>().where((z) => z['id'] is int)
            .map((z) => Map<String, dynamic>.from(z)).toList();
        _catalogueReady = services.isNotEmpty && _zones.isNotEmpty;
        if (!_catalogueReady) {
          _fatal = t('There are no active services or work areas available. Try again or contact AIRway support.',
              'अभी सक्रिय सेवाएँ या क्षेत्र उपलब्ध नहीं हैं। फिर कोशिश करें या AIRway से संपर्क करें।');
        }
      }
    } catch (_) {
      if (mounted) setState(() => _fatal = t('Check your connection and try again. Your entries on this page are kept.',
          'कनेक्शन जाँचकर फिर कोशिश करें। इस पेज पर भरी जानकारी बनी रहेगी।'));
    } finally {
      if (mounted) setState(() => _loading = false);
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
    if (_saving || _picking || _backDialog) return;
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
      final leave = await showDialog<bool>(context: context, builder: (dialog) => AlertDialog(
        scrollable: true,
        title: Text(t('Leave this application?', 'आवेदन से बाहर जाएँ?')),
        content: Text(_existing
            ? t('Your profile is saved. You will need to choose the photo again.',
                'प्रोफ़ाइल सेव है। फ़ोटो फिर से चुननी होगी।')
            : t('Details you have not submitted will be lost.', 'जो जानकारी जमा नहीं हुई है वह हट जाएगी।')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, true), child: Text(t('Leave', 'बाहर जाएँ'))),
          FilledButton(onPressed: () => Navigator.pop(dialog, false), child: Text(t('Keep editing', 'जारी रखें'))),
        ],
      ));
      _backDialog = false;
      if (!mounted || leave != true) return;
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
      case WorkerApplicationStep.zones:
        if (_value('address').isEmpty) errors['address'] = t('Enter your home address.', 'अपने घर का पता लिखें।');
        if (_areas.isEmpty) errors['zones'] = t('Choose at least one work area.', 'कम से कम एक कार्य क्षेत्र चुनें।');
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
          _photo = File(picked.path);
        } else {
          _id = File(picked.path);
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
    final t = AirwayText.tr;
    final previous = _inputs['address']!.text;
    final version = ++_locationVersion;
    setState(() { _locating = true; _locationMessage = null; });
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!mounted || version != _locationVersion) return;
      if (!enabled) {
        _locationMessage = t('Turn on location or enter your address below.', 'लोकेशन चालू करें या नीचे पता लिखें।');
        return;
      }
      var permission = await Geolocator.checkPermission();
      if (!mounted || version != _locationVersion) return;
      if (permission == LocationPermission.denied) permission = await Geolocator.requestPermission();
      if (!mounted || version != _locationVersion) return;
      if (permission != LocationPermission.always && permission != LocationPermission.whileInUse) {
        _locationMessage = t('Type your address or allow location access in Settings.',
            'पता लिखें या सेटिंग में लोकेशन की अनुमति दें।');
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high),
      ).timeout(const Duration(seconds: 20));
      if (!mounted || version != _locationVersion) return;
      String address = '';
      try {
        final match = await LocationApi.reverse(pos.latitude, pos.longitude).timeout(const Duration(seconds: 8));
        address = match['formatted']?.toString().trim() ?? '';
      } catch (_) {
        // The GPS point is useful even when address lookup is offline.
      }
      if (!mounted || version != _locationVersion || _inputs['address']!.text != previous) return;
      int? nearest;
      double best = double.infinity;
      for (final zone in _zones) {
        final lat = double.tryParse(zone['latitude'].toString());
        final lng = double.tryParse(zone['longitude'].toString());
        final radius = double.tryParse(zone['coverage_radius_meters'].toString()) ?? 0;
        if (lat == null || lng == null || radius <= 0) continue;
        final distance = Geolocator.distanceBetween(pos.latitude, pos.longitude, lat, lng);
        if (distance <= radius && distance < best) {
          nearest = zone['id'] as int;
          best = distance;
        }
      }
      _change(() {
        _latitude = pos.latitude;
        _longitude = pos.longitude;
        _suggested = nearest;
        if (address.isNotEmpty) _inputs['address']!.text = address;
        if (_value('address').isNotEmpty) _errors.remove('address');
        _locationMessage = address.isEmpty
            ? t('Location attached. Check your written address.', 'लोकेशन जुड़ गई। अपना पता जाँचें।')
            : t('Location attached. Check your address before continuing.',
                'लोकेशन जुड़ गई। आगे बढ़ने से पहले पता जाँचें।');
      });
    } catch (_) {
      if (mounted && version == _locationVersion) _locationMessage = t('Location unavailable. You can type your address.',
          'लोकेशन नहीं मिली। आप अपना पता लिख सकते हैं।');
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
          zoneIds: _areas.toList(), name: _value('name'), email: _value('email'),
          gender: _gender!, residentialAddress: _value('address'), landmark: _value('landmark'),
          latitude: _latitude, longitude: _longitude, qualification: _value('qualification'),
          equipmentDetails: _value('equipment'), bio: _value('bio'), bankVerification: _bank?.verification,
          schedule: _hours, profilePhoto: _photo, referralCode: _value('referral'),
        );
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
      'residential_address' || 'location' => (WorkerApplicationStep.zones, 'address',
          t('Check your address and location.', 'पता और लोकेशन जाँचें।')),
      'services' || 'service_capabilities' => (WorkerApplicationStep.services, 'services',
          t('Check your selected services and skills.', 'चुनी हुई सेवाएँ और कौशल जाँचें।')),
      'zones' => (WorkerApplicationStep.zones, 'zones', t('Check your work areas.', 'अपने कार्य क्षेत्र जाँचें।')),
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
    final content = _loading || _saving
        ? ApplicationWait(
            label: _loading ? t('Checking your application…', 'आवेदन की जाँच हो रही है…')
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
            WorkerApplicationStep.services => t('Choose work areas', 'कार्य क्षेत्र चुनें'),
            WorkerApplicationStep.zones => t('Set weekly hours', 'समय चुनें'),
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
                ...(switch (_step) {
                  WorkerApplicationStep.photo => this._profileFields(),
                  WorkerApplicationStep.services => this._serviceFields(),
                  WorkerApplicationStep.zones => this._areaFields(),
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
