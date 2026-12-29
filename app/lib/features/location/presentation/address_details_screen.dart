import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/features/location/data/location_api.dart';

import 'location_selection_screen.dart';
import 'location_widgets.dart';

class AddressDetailsScreen extends StatefulWidget {
  const AddressDetailsScreen({
    super.key, required this.pin, this.existingAddress, this.forBooking = false,
  });

  final ServicePin? pin;
  final Map<String, dynamic>? existingAddress;
  final bool forBooking;

  @override
  State<AddressDetailsScreen> createState() => _AddressDetailsScreenState();
}

class _AddressDetailsScreenState extends State<AddressDetailsScreen> {
  final _form = GlobalKey<FormState>();
  final _scroll = ScrollController();
  late final TextEditingController _house, _landmark, _address;
  late ServicePin? _pin;
  Future<Map<String, dynamic>?>? _coverage;

  Future<Map<String, dynamic>?> _checkArea(ServicePin pin) async {
    try {
      return await LocationApi.coverage(pin.point.latitude, pin.point.longitude);
    } catch (_) {
      return null;
    }
  }
  late String _label;
  Map<String, dynamic>? _created;
  bool _saving = false;
  bool _submitted = false;
  String? _error;

  bool get _editing => widget.existingAddress != null;
  bool get _locked => _saving || _created != null;

  @override
  void initState() {
    super.initState();
    _pin = widget.pin;
    if (_pin != null) _coverage = _checkArea(_pin!);
    final existing = widget.existingAddress;
    _house = TextEditingController(text: '${existing?['house_details'] ?? ''}');
    _landmark = TextEditingController(text: '${existing?['landmark'] ?? ''}');
    _address = TextEditingController(text: '${existing?['full_address'] ?? _pin?.address ?? ''}');
    _label = '${existing?['label'] ?? 'home'}';
    if (!const ['home', 'work', 'other'].contains(_label)) _label = 'other';
  }

  @override
  void dispose() {
    _scroll.dispose();
    _house.dispose();
    _address.dispose();
    _landmark.dispose();
    super.dispose();
  }

  Future<void> _changePin() async {
    FocusScope.of(context).unfocus();
    final pin = await Navigator.push<ServicePin>(
      context,
      MaterialPageRoute(builder: (_) => LocationSelectionScreen(
        initialLocation: _pin?.point,
        initialAddress: _address.text.trim(),
        pinOnly: true,
      )),
    );
    if (!mounted || pin == null) return;
    final previous = _address.text.trim();
    final changed = _pin?.point != pin.point;
    final typed = previous.isNotEmpty && previous != _pin?.address;
    if (changed && typed && pin.address != previous) {
      final t = AirwayText.tr;
      final usePin = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text(t('Update the street address?', 'सड़क का पता बदलें?')),
          content: Text(pin.address.isEmpty
              ? t('The new pin has no street address. Keep the one you typed?',
                  'नए पिन का पता नहीं मिला। लिखा हुआ पता रखें?')
              : pin.address),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false),
                child: Text(t('Keep typed address', 'लिखा हुआ पता रखें'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true),
                child: Text(pin.address.isEmpty ? t('Enter again', 'फिर लिखें') : t('Use new address', 'नया पता लें'))),
          ],
        ),
      );
      if (!mounted || usePin == null) return;
      if (usePin) _address.text = pin.address;
    } else if (changed || previous.isEmpty) {
      _address.text = pin.address;
    }
    setState(() {
      _pin = pin;
      _coverage = _checkArea(pin);
      _error = null;
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    FocusScope.of(context).unfocus();
    final t = AirwayText.tr;
    final pin = _pin;
    if (pin == null) {
      _scroll.jumpTo(0);
      setState(() => _error = t('Choose the address on the map first.', 'पहले मैप पर पता चुनें।'));
      return;
    }
    if (_created == null) {
      setState(() {
        _submitted = true;
        _error = null;
      });
      final first = _form.currentState!.validateGranularly().firstOrNull;
      if (first != null) {
        Scrollable.ensureVisible(first.context, alignment: .2, duration: LocationLook.motion(context));
        return;
      }
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      if (widget.forBooking) {
        final area = await (_coverage ??= _checkArea(pin));
        if (!mounted) return;
        if (area?['is_serviceable'] != true) {
          setState(() {
            if (area == null) _coverage = null;
            _error = area == null
                ? t('Could not check this pin. Please retry.', 'पिन की जाँच नहीं हो पाई। फिर कोशिश करें।')
                : t('Choose an address in a supported area.', 'सेवा क्षेत्र के अंदर कोई पता चुनें।');
          });
          return;
        }
      }
      final data = <String, dynamic>{
        'label': _label,
        'house_details': _house.text.trim(),
        'full_address': _address.text.trim(),
        'landmark': _landmark.text.trim(),
        'latitude': pin.point.latitude.toStringAsFixed(6),
        'longitude': pin.point.longitude.toStringAsFixed(6),
      };
      Map<String, dynamic> result;
      if (_editing) {
        final id = widget.existingAddress!['id'];
        final response = await LocationApi.request(
          '/api/v1/auth/addresses/$id/', method: 'PATCH', data: data,
        );
        result = Map<String, dynamic>.from(response as Map);
      } else {
        // If activation fails after POST, retry only activation, never creation.
        _created ??= await LocationApi.saveAddress(data);
        result = _created!;
        if (!widget.forBooking && result['is_default'] != true) {
          result = await LocationApi.setDefault(result['id']);
        }
      }
      if (mounted) Navigator.pop(context, result);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = _created != null
            ? t('Address saved. Try again to set it as your default.',
                'पता सेव हो गया है। डिफ़ॉल्ट बनाने के लिए फिर कोशिश करें।')
            : t('Could not save this address. Check your connection and try again.',
                'पता सेव नहीं हुआ। कनेक्शन जाँचकर फिर कोशिश करें।');
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        if (MediaQuery.disableAnimationsOf(context)) {
          _scroll.jumpTo(_scroll.position.maxScrollExtent);
        } else {
          _scroll.animateTo(_scroll.position.maxScrollExtent,
              duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
        }
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _field(TextEditingController controller, String label, String hint, IconData icon,
      {bool street = false, bool last = false}) {
    return TextFormField(
      controller: controller,
      enabled: !_locked,
      textCapitalization: TextCapitalization.words,
      textInputAction: last ? TextInputAction.done : TextInputAction.next,
      maxLines: street ? 4 : 1,
      minLines: street ? 2 : 1,
      keyboardType: street ? TextInputType.multiline : TextInputType.streetAddress,
      inputFormatters: street ? null : [LengthLimitingTextInputFormatter(255)],
      decoration: InputDecoration(
        labelText: label, hintText: hint, fillColor: Colors.white,
        floatingLabelBehavior: FloatingLabelBehavior.always,
        prefixIcon: Icon(icon, size: 21, color: LocationLook.muted),
        alignLabelWithHint: street,
        errorMaxLines: 2,
      ),
      validator: (value) => (value ?? '').trim().isEmpty
          ? AirwayText.tr('Please fill in this field.', 'यह जानकारी भरें।') : null,
    );
  }

  Widget _pinCard() {
    final t = AirwayText.tr;
    final pin = _pin;
    return Material(
      color: LocationLook.soft,
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _locked ? null : _changePin,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(children: [
            const PlaceIcon(Icons.pin_drop_outlined, active: true),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(pin == null ? t('Add a map pin', 'मैप पर पिन लगाएँ')
                  : t('Selected location', 'चुनी हुई लोकेशन'),
                  style: const TextStyle(color: LocationLook.forest, fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text(pin == null ? t('Required to save', 'सेव करने के लिए ज़रूरी')
                  : pin.address.isEmpty ? t('Pin set on the map', 'मैप पर पिन लगा है') : pin.address,
                  maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13, color: LocationLook.muted, height: 1.35)),
              if (pin != null) FutureBuilder<Map<String, dynamic>?>(
                future: _coverage,
                builder: (context, snapshot) {
                  final area = snapshot.data;
                  final inside = area?['is_serviceable'] == true;
                  final text = snapshot.connectionState == ConnectionState.waiting
                      ? t('Checking service area…', 'सेवा क्षेत्र की जाँच हो रही है…')
                      : area == null ? t('Coverage unconfirmed', 'सेवा क्षेत्र की पुष्टि बाकी है')
                      : inside ? t('In service area · ${area['zone_name']}', 'सेवा क्षेत्र · ${area['zone_name']}')
                      : widget.forBooking ? t('Outside service area · Change pin', 'सेवा क्षेत्र से बाहर · पिन बदलें')
                      : t('You can save this address. Booking is unavailable here.',
                          'पता सेव कर सकते हैं। यहाँ अभी बुकिंग उपलब्ध नहीं है।');
                  return Padding(padding: const EdgeInsets.only(top: 6),
                    child: Semantics(liveRegion: true, child: Text(text,
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700,
                        color: inside ? LocationLook.forest : LocationLook.muted))));
                },
              ),
            ])),
            const SizedBox(width: 8),
            Text(pin == null ? t('Set pin', 'चुनें') : t('Change', 'बदलें'),
                style: const TextStyle(fontWeight: FontWeight.w700, color: LocationLook.forest)),
          ]),
        ),
      ),
    );
  }

  Widget _labels() {
    return Wrap(spacing: 8, runSpacing: 8, children: [
      for (final label in ['home', 'work', 'other'])
        ChoiceChip(
          showCheckmark: false,
          avatar: Icon(addressIcon(label), size: 19,
              color: _label == label ? Colors.white : LocationLook.forest),
          label: Text(addressLabel(label)),
          labelStyle: TextStyle(
            fontWeight: FontWeight.w700,
            color: _label == label ? Colors.white : LocationLook.forest,
          ),
          selected: _label == label,
          selectedColor: LocationLook.forest,
          backgroundColor: Colors.white,
          side: BorderSide(color: _label == label ? LocationLook.forest : LocationLook.outline),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          onSelected: _locked ? null : (_) => setState(() => _label = label),
        ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    return PopScope<Map<String, dynamic>>(
      canPop: !_saving,
      child: Scaffold(
        backgroundColor: LocationLook.paper,
        body: SafeArea(
          top: false,
          child: SingleChildScrollView(
            controller: _scroll,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            child: Column(children: [
              LocationHeader(
                title: _editing ? t('Edit address', 'पता बदलें') : t('Address details', 'पते की जानकारी'),
                locked: _saving,
              ),
              Center(child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 590),
                child: Form(
                  key: _form,
                  autovalidateMode: _submitted ? AutovalidateMode.onUserInteraction : AutovalidateMode.disabled,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      _pinCard(),
                      if (_pin == null && _error != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: Text(_error!, style: const TextStyle(color: AirwayColors.error)),
                        ),
                      const SizedBox(height: 24),
                      Text(t('Help us find your door', 'आप तक कैसे पहुँचें?'), style: LocationLook.title),
                      const SizedBox(height: 20),
                      _field(_house, t('House, flat or floor', 'मकान, फ्लैट या मंज़िल'),
                          t('e.g. Flat 302, Block B', 'जैसे फ्लैट 302, ब्लॉक B'), Icons.apartment_rounded),
                      const SizedBox(height: 18),
                      _field(_address, t('Street and area', 'सड़क और इलाका'),
                          t('Street, locality, city and PIN', 'सड़क, इलाका, शहर और पिन कोड'),
                          Icons.map_outlined, street: true),
                      const SizedBox(height: 18),
                      _field(_landmark, t('Nearby landmark', 'पास की पहचान'),
                          t('e.g. Opposite the park', 'जैसे पार्क के सामने'),
                          Icons.flag_outlined, last: true),
                      const SizedBox(height: 22),
                      Text(t('Save as', 'किस नाम से सेव करें?'), style: LocationLook.title),
                      const SizedBox(height: 10),
                      _labels(),
                      if (!_editing && !widget.forBooking)
                        Padding(
                          padding: const EdgeInsets.only(top: 14),
                          child: Text(t('This will be your default service address.',
                              'यह आपकी सेवा का डिफ़ॉल्ट पता होगा।'),
                              style: const TextStyle(color: LocationLook.muted, fontSize: 13)),
                        ),
                      if (_error != null && _pin != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 16),
                          child: Semantics(liveRegion: true,
                              child: Text(_error!, style: const TextStyle(color: AirwayColors.error))),
                        ),
                      const SizedBox(height: 22),
                      LocationButton(
                        text: _saving ? t('Saving…', 'सेव कर रहे हैं…')
                            : _created != null ? t('Retry setting default', 'फिर डिफ़ॉल्ट बनाएँ')
                            : _editing ? t('Save changes', 'बदलाव सेव करें')
                            : t('Save and use address', 'पता सेव करें और चुनें'),
                        busy: _saving, onPressed: _save, icon: Icons.check_rounded,
                      ),
                    ]),
                  ),
                ),
              )),
            ]),
          ),
        ),
      ),
    );
  }
}
