part of 'worker_application_screen.dart';

extension _ApplicationSteps on _WorkerApplicationScreenState {
  String get _title {
    final t = AirwayText.tr;
    return switch (_step) {
      WorkerApplicationStep.photo => _existing ? t('Your profile photo', 'आपकी प्रोफ़ाइल फ़ोटो')
          : t('Your profile', 'आपकी प्रोफ़ाइल'),
      WorkerApplicationStep.services => t('Services & skills', 'सेवाएँ और कौशल'),
      WorkerApplicationStep.zones => t('Address & work areas', 'पता और कार्य क्षेत्र'),
      WorkerApplicationStep.schedule => t('Weekly availability', 'साप्ताहिक समय'),
      WorkerApplicationStep.idDocument => _existing ? t('Identity document', 'पहचान पत्र')
          : t('Identity & payout', 'पहचान और भुगतान'),
      WorkerApplicationStep.review => t('Review your application', 'अपना आवेदन जाँचें'),
    };
  }

  String get _hint {
    final t = AirwayText.tr;
    return switch (_step) {
      WorkerApplicationStep.photo => _existing
          ? t('Your details are saved. Add a clear photo of your face.', 'जानकारी सेव है। चेहरे की साफ़ फ़ोटो जोड़ें।')
          : t('Use the name on your government ID. Keep your ID ready for step 5.',
              'सरकारी पहचान पत्र वाला नाम लिखें। पाँचवें चरण में पहचान पत्र चाहिए।'),
      WorkerApplicationStep.services => t('Select the jobs you can do. Add specific skills where available.',
          'जो काम आप कर सकते हैं उन्हें चुनें। उपलब्ध कौशल भी जोड़ सकते हैं।'),
      WorkerApplicationStep.zones => t('Your home address and the places you work can be different.',
          'घर का पता और काम करने के क्षेत्र अलग हो सकते हैं।'),
      WorkerApplicationStep.schedule => t('Choose the days and times you can take bookings.',
          'बुकिंग लेने के लिए दिन और समय चुनें।'),
      WorkerApplicationStep.idDocument => _replacing
          ? t('A new photo replaces your pending ID for review.', 'नई फ़ोटो जाँच के लिए मौजूदा पहचान पत्र की जगह लेगी।')
          : _existing ? t('Your other details are saved. Submit your ID to continue.',
              'बाकी जानकारी सेव है। आगे बढ़ने के लिए पहचान पत्र भेजें।')
          : t('Add a government ID for verification. You can set up payouts later.',
              'जाँच के लिए सरकारी पहचान पत्र जोड़ें। भुगतान खाता बाद में भी जोड़ सकते हैं।'),
      WorkerApplicationStep.review => t('Tap any section to edit it before you submit.',
          'जमा करने से पहले जानकारी बदलने के लिए उस हिस्से पर टैप करें।'),
    };
  }

  IconData get _icon => switch (_step) {
    WorkerApplicationStep.photo => Icons.person_outline_rounded,
    WorkerApplicationStep.services => Icons.handyman_outlined,
    WorkerApplicationStep.zones => Icons.map_outlined,
    WorkerApplicationStep.schedule => Icons.calendar_month_outlined,
    WorkerApplicationStep.idDocument => Icons.badge_outlined,
    WorkerApplicationStep.review => Icons.fact_check_outlined,
  };

  Widget _error(String key) => _errors[key] == null ? const SizedBox.shrink()
      : Padding(padding: const EdgeInsets.only(top: 6, bottom: 5),
          child: Semantics(liveRegion: true,
            child: Text(_errors[key]!, style: CustomerUi.detail.copyWith(color: AirwayColors.error))));

  Widget _input(String key, String label, IconData icon, {
    int lines = 1, int? limit, TextInputType? type, String? hint,
    TextCapitalization caps = TextCapitalization.sentences,
    bool last = false, ValueChanged<String>? changed,
  }) {
    return TextField(
      key: _anchor(key), controller: _inputs[key], keyboardType: type,
      onChanged: (text) {
        if (key != 'zoneSearch') _dirty = true;
        if (_errors.containsKey(key)) _change(() => _errors.remove(key));
        changed?.call(text);
      },
      textCapitalization: caps, maxLength: limit, maxLines: lines, minLines: 1,
      autocorrect: key != 'referral' && key != 'email',
      textInputAction: last ? TextInputAction.done : lines > 1 ? TextInputAction.newline : TextInputAction.next,
      style: CustomerUi.title.copyWith(fontWeight: FontWeight.w500),
      decoration: InputDecoration(
        prefixIcon: Icon(icon, size: 18, color: CustomerUi.sub),
        labelText: label, labelStyle: CustomerUi.detail.copyWith(fontSize: 13),
        hintText: hint, hintStyle: CustomerUi.detail, errorText: _errors[key],
        counterText: '', floatingLabelBehavior: FloatingLabelBehavior.always,
      ),
    );
  }

  Widget _panel(List<Widget> children, {Key? key}) => CustomerPanel(
    key: key, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
  );

  List<Widget> _profileFields() {
    final t = AirwayText.tr;
    return [
      if (_info.photoStatus == 'rejected')
        ApplicationNote(t('Your last photo was not accepted. Use a well-lit, front-facing photo.',
            'पिछली फ़ोटो स्वीकार नहीं हुई। अच्छी रोशनी में सामने से फ़ोटो लें।'), warning: true),
      _panel(key: _anchor('photo'), [
        Row(children: [
          CircleAvatar(radius: 32, backgroundColor: CustomerUi.wash,
            foregroundImage: _photo == null ? null : FileImage(_photo!),
            onForegroundImageError: _photo == null ? null : (_, _) {},
            child: const Icon(Icons.person_outline_rounded, size: 30, color: CustomerUi.accent)),
          const SizedBox(width: 14),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(t('Profile photo', 'प्रोफ़ाइल फ़ोटो'), style: CustomerUi.heading),
            const SizedBox(height: 3),
            Text(t('Face the camera in good light.', 'अच्छी रोशनी में कैमरे की ओर देखें।'), style: CustomerUi.detail),
            TextButton.icon(
              onPressed: _busy ? null : () => _pick(profile: true, source: ImageSource.camera),
              style: TextButton.styleFrom(padding: EdgeInsets.zero),
              icon: Icon(_photo == null ? Icons.photo_camera_outlined : Icons.refresh_rounded, size: 17),
              label: Text(_photo == null ? t('Take photo', 'फ़ोटो लें') : t('Retake photo', 'दोबारा लें')),
            ),
          ])),
        ]),
        _error('photo'),
      ]),
      if (!_existing) ...[
        const SizedBox(height: 12),
        _panel([
          Text(t('Personal details', 'व्यक्तिगत जानकारी'), style: CustomerUi.heading),
          const SizedBox(height: 15),
          _input('name', t('Full legal name', 'पूरा कानूनी नाम'), Icons.person_outline_rounded,
            limit: 150, caps: TextCapitalization.words, type: TextInputType.name),
          const SizedBox(height: 14),
          _input('email', t('Email address', 'ईमेल पता'), Icons.mail_outline_rounded,
            limit: 254, caps: TextCapitalization.none, type: TextInputType.emailAddress,
            hint: 'name@example.com', last: true),
          const SizedBox(height: 16),
          Text(t('Gender', 'लिंग'), key: _anchor('gender'), style: CustomerUi.title),
          Text(t('Used for matching service requests.', 'सेवा के अनुरोध मिलाने में मदद करता है।'),
              style: CustomerUi.detail),
          const SizedBox(height: 6),
          Wrap(spacing: 7, runSpacing: 2, children: [
            for (final item in _genders.entries)
              ChoiceChip(label: Text(item.value), selected: _gender == item.key,
                onSelected: (_) => _change(() { _gender = item.key; _errors.remove('gender'); })),
          ]),
          _error('gender'),
        ]),
      ],
    ];
  }

  Map<String, String> get _genders => {
    'male': AirwayText.tr('Male', 'पुरुष'), 'female': AirwayText.tr('Female', 'महिला'),
    'other': AirwayText.tr('Other', 'अन्य'),
  };

  List<Widget> _serviceFields() {
    final t = AirwayText.tr;
    return [
      ApplicationServices(
        key: _anchor('services'), services: _services,
        selected: _selected, skills: _skills, error: _errors['services'],
        onSelect: (services, selected) => _change(() {
          for (final service in services) {
            if (selected) {
              _selected.add(service.id);
            } else {
              _selected.remove(service.id);
              _skills.remove(service.id);
            }
          }
          _errors.remove('services');
        }),
        onSkills: (id, tasks) => _change(() {
          _skills[id] = tasks;
          _errors.remove('services');
        }),
      ),
      const SizedBox(height: 12),
      CustomerPanel(padding: EdgeInsets.zero, child: ExpansionTile(
        initiallyExpanded: ['qualification', 'equipment', 'bio'].any((key) => _value(key).isNotEmpty),
        title: Text(t('Work background', 'काम की जानकारी'), style: CustomerUi.title),
        subtitle: Text(t('Optional · Training, tools and experience', 'वैकल्पिक · प्रशिक्षण, औज़ार और अनुभव'),
            style: CustomerUi.detail),
        childrenPadding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
        children: [
          _input('qualification', t('Training or qualification', 'प्रशिक्षण या योग्यता'), Icons.school_outlined, limit: 255),
          const SizedBox(height: 14),
          _input('equipment', t('Tools you can bring', 'आपके औज़ार'), Icons.home_repair_service_outlined, lines: 3),
          const SizedBox(height: 14),
          _input('bio', t('About your work', 'अपने काम के बारे में'), Icons.notes_rounded, lines: 4),
        ],
      )),
    ];
  }

  String _zoneName(Map<String, dynamic> zone) =>
      [zone['name'], zone['city_name']].whereType<String>().where((s) => s.isNotEmpty).join(' · ');

  List<Widget> _areaFields() {
    final t = AirwayText.tr;
    final query = _value('zoneSearch').toLowerCase();
    final matches = _zones.where((z) => _zoneName(z).toLowerCase().contains(query)).toList();
    if (_suggested != null) {
      final first = matches.indexWhere((z) => z['id'] == _suggested);
      if (first > 0) matches.insert(0, matches.removeAt(first));
    }
    return [
      _panel([
        Text(t('Home address', 'घर का पता'), style: CustomerUi.heading),
        const SizedBox(height: 9),
        OutlinedButton.icon(
          onPressed: _busy ? null : _locate,
          icon: _locating ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.my_location_rounded, size: 18),
          label: Text(_locating ? t('Finding address…', 'पता खोज रहे हैं…')
              : t('Use current location', 'वर्तमान लोकेशन लें')),
        ),
        if (_locationMessage != null)
          Text(_locationMessage!, style: CustomerUi.detail),
        if (_latitude != null)
          Align(alignment: Alignment.centerLeft, child: TextButton(
            onPressed: _locating ? null : () => _change(() {
              _latitude = _longitude = null;
              _suggested = null;
              _locationMessage = null;
            }),
            child: Text(t('Remove GPS location', 'GPS लोकेशन हटाएँ')),
          )),
        const SizedBox(height: 14),
        _input('address', t('Residential address', 'आवासीय पता'), Icons.home_outlined, lines: 4,
            hint: t('House, street and locality', 'मकान, गली और इलाका')),
        const SizedBox(height: 14),
        _input('landmark', t('Landmark (optional)', 'लैंडमार्क (वैकल्पिक)'), Icons.flag_outlined,
            limit: 255, last: true),
      ]),
      const SizedBox(height: 12),
      _panel(key: _anchor('zones'), [
        Text(t('Work areas · ${_areas.length} selected', 'कार्य क्षेत्र · ${_areas.length} चुने गए'),
            style: CustomerUi.heading),
        const SizedBox(height: 4),
        Text(t('Choose every area you can travel to.', 'जहाँ आप काम करने जा सकते हैं, वे सभी क्षेत्र चुनें।'),
            style: CustomerUi.detail),
        _error('zones'),
        if (_zones.length > 4) ...[
          const SizedBox(height: 12),
          ApplicationSearch(controller: _inputs['zoneSearch']!,
              hint: t('Search area or city', 'क्षेत्र या शहर खोजें'), onChange: () => _refreshFields()),
        ],
        const SizedBox(height: 8),
        if (matches.isEmpty) Text(t('No matching areas. Try a city name.', 'कोई क्षेत्र नहीं मिला। शहर का नाम खोजें।'),
            style: CustomerUi.detail),
        for (final zone in matches)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero, dense: true, controlAffinity: ListTileControlAffinity.leading,
            value: _areas.contains(zone['id']),
            title: Text(_zoneName(zone), style: CustomerUi.title),
            subtitle: zone['id'] == _suggested
                ? Text(t('Near your location', 'आपकी लोकेशन के पास'), style: CustomerUi.action) : null,
            onChanged: (value) => _change(() {
              if (value == true) {
                _areas.add(zone['id'] as int);
              } else {
                _areas.remove(zone['id']);
              }
              _errors.remove('zones');
            }),
          ),
      ]),
    ];
  }
  Map<String, String> _dayHours(int day) =>
      _previousHours[day] ?? {'start': '09:00', 'end': '18:00'};

  void _chooseDay(int day, bool selected) {
    if (selected) {
      _hours.putIfAbsent(day, () => _dayHours(day));
    } else {
      final previous = _hours.remove(day);
      if (previous != null) _previousHours[day] = previous;
    }
    _errors.remove('schedule');
  }

  List<Widget> _scheduleFields() {
    final t = AirwayText.tr;
    final days = _hours.keys.toList()..sort();
    final first = days.firstOrNull;
    final presets = [
      (t('Mon–Fri', 'सोम–शुक्र'), <int>{0, 1, 2, 3, 4}),
      (t('Weekends', 'सप्ताहांत'), <int>{5, 6}),
      (t('Every day', 'हर दिन'), <int>{0, 1, 2, 3, 4, 5, 6}),
    ];
    return [
      _panel(key: _anchor('schedule'), [
        Text(t('${days.length} of 7 days selected', '7 में से ${days.length} दिन चुने गए'), style: CustomerUi.heading),
        const SizedBox(height: 6),
        Wrap(spacing: 6, runSpacing: 3, children: [
          for (final preset in presets)
            ChoiceChip(label: Text(preset.$1), showCheckmark: false,
              selected: days.length == preset.$2.length && days.every(preset.$2.contains),
              onSelected: (_) => _change(() {
                for (var i = 0; i < 7; i++) {
                  _chooseDay(i, preset.$2.contains(i));
                }
              })),
        ]),
        if (first != null && days.length > 1)
          TextButton.icon(
            icon: const Icon(Icons.copy_rounded, size: 16),
            label: Text(t('Copy ${WorkerWeek.weekday(first)} hours to selected days',
                'चुने हुए दिनों पर ${WorkerWeek.weekday(first)} का समय लगाएँ')),
            onPressed: () {
              final previous = {for (final day in days) day: Map<String, String>.of(_hours[day]!)};
              _change(() {
                for (final day in days.skip(1)) {
                  _hours[day] = Map<String, String>.of(_hours[first]!);
                }
                _errors.remove('schedule');
              });
              ScaffoldMessenger.of(context)
                ..hideCurrentSnackBar()
                ..showSnackBar(SnackBar(
                  content: Text(t('Hours copied', 'समय कॉपी हुआ')),
                  action: SnackBarAction(label: t('Undo', 'पूर्ववत करें'), onPressed: () {
                    if (mounted && !_saving && !_existing && _step == WorkerApplicationStep.schedule) {
                      _change(() {
                        for (final day in days.where(_hours.containsKey)) {
                          _hours[day] = previous[day]!;
                        }
                      });
                    }
                  }),
                ));
            },
          ),
        _error('schedule'),
      ]),
      const SizedBox(height: 12),
      WorkerWeek(hours: _hours, format: _timeText, onTime: _pickScheduleTime,
        onToggle: (day, selected) => _change(() => _chooseDay(day, selected))),
    ];
  }

  List<Widget> _idFields() {
    final t = AirwayText.tr;
    return [
      if (_info.idStatus == 'rejected')
        ApplicationNote(t('Your previous ID was not accepted. Choose a clearer photo or another ID.',
            'पिछला पहचान पत्र स्वीकार नहीं हुआ। साफ़ फ़ोटो या दूसरा पहचान पत्र चुनें।'), warning: true),
      _panel(key: _anchor('id'), [
        Text(t('Document type', 'पहचान पत्र का प्रकार'), style: CustomerUi.heading),
        const SizedBox(height: 6),
        Wrap(spacing: 8, runSpacing: 4, children: [
          for (final item in {'aadhaar': t('Aadhaar', 'आधार'), 'id': t('Other ID', 'अन्य पहचान पत्र')}.entries)
            ChoiceChip(
              label: Text(item.value), selected: _idType == item.key,
              onSelected: _replacing || _picking ? null : (_) {
                if (_idType == item.key) return;
                _change(() { _idType = item.key; _id = null; _errors.remove('id'); });
              },
            ),
        ]),
        const SizedBox(height: 10),
        AnimatedSize(duration: CustomerUi.motion(context), child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(color: _id == null ? CustomerUi.soft : CustomerUi.wash,
              borderRadius: BorderRadius.circular(14), border: Border.all(color: CustomerUi.line)),
          child: Column(children: [
            Icon(_id == null ? Icons.badge_outlined : Icons.check_circle_rounded, color: CustomerUi.accent, size: 30),
            const SizedBox(height: 9),
            Text(_id == null ? t('Show all four corners', 'चारों कोने दिखने चाहिए')
                : t('$_idLabel photo selected', '$_idLabel की फ़ोटो चुनी गई'),
                textAlign: TextAlign.center, style: CustomerUi.title),
            const SizedBox(height: 4),
            Text(_id == null ? t('Use a clear photo without glare · Up to 5 MB',
                'बिना चमक की साफ़ फ़ोटो लें · अधिकतम 5 MB')
                : t('Preview it before submitting.', 'जमा करने से पहले जाँचें।'),
                textAlign: TextAlign.center, style: CustomerUi.detail),
            if (_id != null)
              Wrap(alignment: WrapAlignment.center, children: [
                TextButton(onPressed: () => _preview(_id!), child: Text(t('Preview', 'देखें'))),
                TextButton(onPressed: () => _change(() => _id = null), child: Text(t('Remove', 'हटाएँ'))),
              ]),
          ]),
        )),
        _error('id'),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 6, alignment: WrapAlignment.center, children: [
          OutlinedButton.icon(onPressed: _busy ? null : () => _pick(profile: false, source: ImageSource.camera),
              icon: const Icon(Icons.photo_camera_outlined, size: 18), label: Text(t('Camera', 'कैमरा'))),
          OutlinedButton.icon(onPressed: _busy ? null : () => _pick(profile: false, source: ImageSource.gallery),
              icon: const Icon(Icons.image_outlined, size: 18), label: Text(t('Gallery', 'गैलरी'))),
        ]),
      ]),
      if (!_existing) ...[
        const SizedBox(height: 18),
        Text(t('Payout account (optional)', 'भुगतान खाता (वैकल्पिक)'), style: CustomerUi.heading),
        const SizedBox(height: 8),
        WorkerPayoutAccount(key: _anchor('bank'), bank: _bank, draft: true, enabled: !_busy,
          onApply: (value) async {
            if (mounted) _change(() { _bank = value; _errors.remove('bank'); });
          }),
        _error('bank'),
        if (_bank != null)
          TextButton(onPressed: _busy ? null : () => _change(() {
            _bank = null;
            _errors.remove('bank');
          }), child: Text(t('Add later', 'बाद में जोड़ें'))),
      ],
    ];
  }

  void _preview(File file) {
    showDialog<void>(context: context, builder: (dialog) => Dialog.fullscreen(
      backgroundColor: Colors.black,
      child: SafeArea(child: Stack(fit: StackFit.expand, children: [
        InteractiveViewer(maxScale: 5, child: Image.file(file, fit: BoxFit.contain,
          errorBuilder: (_, _, _) => Center(child: Text(
              AirwayText.tr('Choose a different image.', 'दूसरी फ़ोटो चुनें।'),
              style: const TextStyle(color: Colors.white))))),
        Positioned(right: 12, top: 10, child: IconButton.filled(
          onPressed: () => Navigator.pop(dialog), icon: const Icon(Icons.close_rounded),
          tooltip: AirwayText.tr('Close', 'बंद करें'))),
      ])),
    ));
  }

  Widget _reviewItem(WorkerApplicationStep step, IconData icon, String label, Iterable<String> lines) {
    final t = AirwayText.tr;
    return Padding(padding: const EdgeInsets.only(bottom: 10),
      child: CustomerPanel(onTap: () => _move(step, editing: true),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Icon(icon, color: CustomerUi.accent, size: 19),
            const SizedBox(width: 8),
            Expanded(child: Text(label, style: CustomerUi.heading)),
            Text(t('Edit', 'बदलें'), style: CustomerUi.action),
            const SizedBox(width: 3),
            const Icon(Icons.chevron_right_rounded, size: 17, color: CustomerUi.accent),
          ]),
          const SizedBox(height: 6),
          for (final line in lines.where((s) => s.isNotEmpty))
            Padding(padding: const EdgeInsets.only(top: 3), child: Text(line, style: CustomerUi.detail)),
        ]),
      ));
  }

  List<Widget> _reviewFields() {
    final t = AirwayText.tr;
    final days = _hours.keys.toList()..sort();
    return [
      _reviewItem(WorkerApplicationStep.photo, Icons.person_outline, t('Profile', 'प्रोफ़ाइल'),
          [_value('name'), _value('email'), _genders[_gender] ?? '']),
      _reviewItem(WorkerApplicationStep.services, Icons.handyman_outlined, t('Services & skills', 'सेवाएँ और कौशल'), [
        for (final service in _services.where((s) => _selected.contains(s.id)))
          [service.title, if (_skills[service.id]?.isNotEmpty == true) _skills[service.id]!.join(', ')].join(' · '),
        _value('qualification'), _value('equipment'), _value('bio'),
      ]),
      _reviewItem(WorkerApplicationStep.zones, Icons.map_outlined, t('Address & work areas', 'पता और कार्य क्षेत्र'), [
        _value('address'), _value('landmark'),
        if (_latitude != null) t('GPS location attached', 'GPS लोकेशन जुड़ी है'),
        for (final area in _zones.where((z) => _areas.contains(z['id']))) _zoneName(area),
      ]),
      _reviewItem(WorkerApplicationStep.schedule, Icons.calendar_month_outlined, t('Weekly hours', 'साप्ताहिक समय'), [
        for (final day in days)
          '${WorkerWeek.weekday(day)} · ${_timeText(_hours[day]!['start']!)} – ${_timeText(_hours[day]!['end']!)}',
      ]),
      _reviewItem(WorkerApplicationStep.idDocument, Icons.badge_outlined,
          t('Identity & payout', 'पहचान और भुगतान'), [
        _id == null ? t('ID photo missing', 'पहचान पत्र की फ़ोटो नहीं है') : _idLabel,
        _bank?.masked ?? t('Payout account · Add later', 'भुगतान खाता · बाद में जोड़ें'),
      ]),
      _panel([
        _input('referral', t('Worker referral (optional)', 'वर्कर रेफ़रल (वैकल्पिक)'), Icons.card_giftcard_rounded,
            hint: t('Enter worker code', 'वर्कर कोड लिखें'), limit: 12,
            caps: TextCapitalization.characters, last: true),
        const SizedBox(height: 12),
        Text(t('Submitting updates your account details and sends your application to AIRway for review.',
            'आवेदन जमा करने पर खाते की जानकारी अपडेट होगी और AIRway आवेदन की जाँच करेगा।'), style: CustomerUi.detail),
      ]),
    ];
  }

  Widget _statusView() {
    final t = AirwayText.tr;
    final approved = _info.status == 'approved';
    final pending = _info.pending;
    final title = approved ? t('Application approved', 'आवेदन स्वीकृत')
        : pending ? t('Under review', 'समीक्षा जारी है')
        : _info.status == 'suspended' ? t('Worker access paused', 'वर्कर मोड रुका है')
        : t('Application not approved', 'आवेदन स्वीकार नहीं हुआ');
    final detail = approved
        ? t('Open Profile and choose Switch to worker mode.', 'प्रोफ़ाइल में जाकर वर्कर मोड चुनें।')
        : pending ? t('AIRway will review your details. You can check progress here.',
            'AIRway आपकी जानकारी जाँचेगा। स्थिति यहाँ देख सकते हैं।')
        : t('Contact AIRway support for the next steps.', 'आगे की जानकारी के लिए AIRway सपोर्ट से संपर्क करें।');
    Widget statusRow(String name, String? status) {
      final verified = status == 'verified';
      return Padding(padding: const EdgeInsets.symmetric(vertical: 9), child: Row(children: [
        Icon(verified ? Icons.check_circle_outline_rounded : Icons.schedule_rounded,
            color: verified ? CustomerUi.accent : CustomerUi.amber, size: 19),
        const SizedBox(width: 9),
        Expanded(child: Text(name, style: CustomerUi.title)),
        Flexible(child: Text(verified ? t('Verified', 'जाँच पूरी') : t('In review', 'जाँच जारी'),
            textAlign: TextAlign.end, style: CustomerUi.detail)),
      ]));
    }
    return ListView(padding: const EdgeInsets.fromLTRB(16, 20, 16, 24), children: [
      if (_message != null) ApplicationNote(_message!, warning: true),
      _panel([
        Center(child: TweenAnimationBuilder<double>(
          tween: Tween<double>(begin: .82, end: 1), duration: CustomerUi.motion(context, 280),
          curve: Curves.easeOutCubic,
          builder: (_, value, child) => Transform.scale(scale: value, child: child),
          child: CustomerIcon(approved ? Icons.verified_outlined : pending
              ? Icons.fact_check_outlined : Icons.info_outline_rounded, large: true),
        )),
        const SizedBox(height: 14),
        Text(title, style: CustomerUi.page, textAlign: TextAlign.center),
        const SizedBox(height: 7),
        if (_info.reason?.isNotEmpty == true && !approved && !pending)
          Padding(padding: const EdgeInsets.only(bottom: 8),
              child: Text(_info.reason!, style: CustomerUi.title, textAlign: TextAlign.center)),
        Text(detail, style: CustomerUi.detail, textAlign: TextAlign.center),
        if (pending) ...[
          const Divider(height: 28),
          statusRow(t('Profile photo', 'प्रोफ़ाइल फ़ोटो'), _info.photoStatus),
          statusRow(t('Identity document', 'पहचान पत्र'), _info.idStatus),
          if (_info.canReplaceId)
            TextButton.icon(onPressed: _replaceId, icon: const Icon(Icons.upload_file_outlined, size: 18),
                label: Text(t('Replace pending ID', 'जाँच से पहले पहचान पत्र बदलें'))),
        ],
      ]),
      const SizedBox(height: 16),
      FilledButton(style: CustomerUi.primary, onPressed: _back,
        child: Text(t('Done', 'हो गया'))),
      if (!approved)
        TextButton.icon(icon: const Icon(Icons.support_agent_rounded, size: 19),
            onPressed: _support, label: Text(t('Help & support', 'मदद और सहायता'))),
    ]);
  }
}
