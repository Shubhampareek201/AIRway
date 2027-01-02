import 'package:airway/core/widgets/customer_ui.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:airway/features/booking/data/booking_api.dart';
import 'package:airway/core/localization/airway_text.dart';

class BookingScheduleResult {
  final DateTime scheduledAt;
  final DateTime? dropScheduledAt;
  final Map<String, dynamic> categoryAnswers;

  const BookingScheduleResult({
    required this.scheduledAt,
    this.dropScheduledAt,
    this.categoryAnswers = const {},
  });
}

/// Two-page date/time picker. Availability always comes from the booking API;
/// the client never treats a locally generated slot as confirmed.
class BookingScheduleScreen extends StatefulWidget {
  final int serviceId;
  final String? serviceTitle;
  final int addressId;
  final int? variantId;
  final int quantity;
  final String bookingMode;
  final Map<String, dynamic> categoryAnswers;
  final int? cartItemId;
  final int? excludeBookingId;
  final DateTime? initialDate;
  final TimeOfDay? initialTime;
  final TimeOfDay? initialDropTime;

  const BookingScheduleScreen({
    super.key,
    required this.serviceId,
    this.serviceTitle,
    required this.addressId,
    this.variantId,
    this.quantity = 1,
    this.bookingMode = 'scheduled',
    this.categoryAnswers = const {},
    this.cartItemId,
    this.excludeBookingId,
    this.initialDate,
    this.initialTime,
    this.initialDropTime,
  });

  @override
  State<BookingScheduleScreen> createState() => _BookingScheduleScreenState();
}

class _ScheduleSlotOption {
  final TimeOfDay time;
  final bool available;
  final String message;

  const _ScheduleSlotOption({
    required this.time,
    required this.available,
    required this.message,
  });
}

class _BookingScheduleScreenState extends State<BookingScheduleScreen> {
  int _slotRequest = 0;
  int _calendarVersion = 0;

  late DateTime _selectedDate;
  TimeOfDay? _selectedTime;
  TimeOfDay _dropTime = const TimeOfDay(hour: 17, minute: 0);
  List<TimeOfDay> _availableSlots = [];
  List<_ScheduleSlotOption> _slotOptions = [];
  bool _checking = false;
  String? _slotError;
  bool _femalePreferenceUnavailable = false;
  bool _updatingPreference = false;
  bool _interestSaving = false;
  late Map<String, dynamic> _categoryAnswers;
  int _page = 0;

  bool get _isPickupDrop => widget.bookingMode == 'pickup_drop';

  @override
  void initState() {
    super.initState();
    final tomorrow = DateTime.now().add(const Duration(days: 1));
    final initial = widget.initialDate ?? tomorrow;
    final today = DateUtils.dateOnly(DateTime.now());
    final last = DateUtils.addDaysToDate(today, 90);
    _selectedDate = initial.isBefore(today) ? today :
        initial.isAfter(last) ? last : DateUtils.dateOnly(initial);
    _selectedTime = widget.initialTime;
    _dropTime = widget.initialDropTime ?? const TimeOfDay(hour: 17, minute: 0);
    _categoryAnswers = Map<String, dynamic>.from(widget.categoryAnswers);
  }

  DateTime _at(TimeOfDay time) => DateTime(
        _selectedDate.year,
        _selectedDate.month,
        _selectedDate.day,
        time.hour,
        time.minute,
      );

  Future<void> _continueToTime() async {
    final today = DateUtils.dateOnly(DateTime.now());
    setState(() {
      if (_selectedDate.isBefore(today)) _selectedDate = today;
      _page = 1;
      _selectedTime = DateUtils.isSameDay(_selectedDate, widget.initialDate)
          ? widget.initialTime : null;
      _slotError = null;
    });
    await _loadSlots();
  }

  Future<void> _loadSlots() async {
    final request = ++_slotRequest;
    setState(() {
      _checking = true;
      _slotError = null;
      _femalePreferenceUnavailable = false;
      _availableSlots = [];
      _slotOptions = [];
    });

    final candidates = <TimeOfDay>[];
    for (var hour = 9; hour <= 18; hour++) {
      final slot = TimeOfDay(hour: hour, minute: 0);
      final startsAt = _at(slot);
      if (!startsAt.isAfter(DateTime.now())) continue;
      if (_isPickupDrop && !_at(_dropTime).isAfter(startsAt)) continue;
      candidates.add(slot);
    }

    try {
      final results = await Future.wait(candidates.map((slot) {
        return BookingApi.checkSlotAvailability(
          serviceId: widget.serviceId,
          scheduledAt: _at(slot),
          dropScheduledAt: _isPickupDrop ? _at(_dropTime) : null,
          variantId: widget.variantId,
          addressId: widget.addressId,
          quantity: widget.quantity,
          bookingMode: widget.bookingMode,
          categoryAnswers: _categoryAnswers,
          excludeBookingId: widget.excludeBookingId,
        );
      }));
      if (!mounted || request != _slotRequest) return;
      final options = <_ScheduleSlotOption>[
        for (var i = 0; i < candidates.length; i++)
          _ScheduleSlotOption(
            time: candidates[i],
            available: results[i]['available'] == true,
            message: results[i]['message']?.toString() ?? '',
          ),
      ];
      final available = options
          .where((option) => option.available)
          .map((option) => option.time)
          .toList();
      setState(() {
        _slotOptions = options;
        _availableSlots = available;
        _checking = false;
        if (available.isEmpty) {
          _selectedTime = null;
          Map<String, dynamic>? preferenceFailure;
          for (final result in results) {
            if (result['reason'] == 'female_professional_unavailable') {
              preferenceFailure = result;
              break;
            }
          }
          _femalePreferenceUnavailable = preferenceFailure != null;
          _slotError = preferenceFailure?['message']?.toString() ??
              AirwayText.tr('No times available. Choose another date.', 'समय उपलब्ध नहीं है। दूसरी तारीख चुनें।');
        } else if (_selectedTime != null &&
            !available.any((slot) =>
                slot.hour == _selectedTime!.hour &&
                slot.minute == _selectedTime!.minute)) {
          _selectedTime = null;
        }
      });
    } catch (_) {
      if (!mounted || request != _slotRequest) return;
      setState(() {
        _checking = false;
        _selectedTime = null;
        _slotError = AirwayText.tr('Could not check availability. Please retry.', 'उपलब्धता नहीं मिली। फिर कोशिश करें।');
      });
    }
  }

  Future<void> _changeToNoPreference() async {
    if (widget.cartItemId == null || _updatingPreference) return;
    setState(() => _updatingPreference = true);
    try {
      final answers = Map<String, dynamic>.from(_categoryAnswers)
        ..['professional_preference'] = 'any';
      await BookingApi.updateCartItem(
        itemId: widget.cartItemId!,
        data: {'category_answers': answers},
      );
      if (!mounted) return;
      _categoryAnswers = answers;
      setState(() {
        _femalePreferenceUnavailable = false;
        _slotError = null;
        _selectedTime = null;
        _updatingPreference = false;
      });
      await _loadSlots();
    } catch (e) {
      if (!mounted) return;
      setState(() => _updatingPreference = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Could not update preference: $e', 'पसंद अपडेट नहीं हो सकी: $e'))),
      );
    }
  }

  Future<void> _requestAvailabilityAlert(TimeOfDay time) async {
    if (_interestSaving || widget.excludeBookingId != null) return;
    final t = AirwayText.tr;
    final start = _at(time);
    final drop = _isPickupDrop ? _at(_dropTime) : null;
    if (!start.isAfter(DateTime.now())) return;
    final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: Text(t('Notify me when available', 'उपलब्ध होने पर बताएँ')),
      content: Text(t('Get an alert if this time becomes available. No booking or payment is created.',
          'यह समय उपलब्ध होने पर सूचना मिलेगी। कोई बुकिंग या भुगतान नहीं होगा।')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t('Cancel', 'रद्द करें'))),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(t('Notify me', 'सूचना दें'))),
      ],
    ));
    if (confirmed != true || !mounted) return;
    setState(() => _interestSaving = true);
    try {
      final result = await BookingApi.request('/api/v1/bookings/availability-interests/',
        method: 'POST', data: {
          'service': widget.serviceId, 'address_id': widget.addressId,
          'scheduled_at': start.toUtc().toIso8601String(), 'booking_mode': widget.bookingMode,
          'quantity': widget.quantity, 'category_answers': _categoryAnswers,
          if (widget.variantId != null) 'variant_id': widget.variantId,
          if (drop != null) 'drop_scheduled_at': drop.toUtc().toIso8601String(),
        });
      if (!mounted) return;
      final id = result is Map ? result['id'] : null;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(t('Availability alert requested. A slot is not reserved.', 'उपलब्धता की सूचना का अनुरोध किया। समय आरक्षित नहीं है।')),
        action: id == null ? null : SnackBarAction(label: t('Cancel alert', 'सूचना रद्द करें'), onPressed: () async {
          try {
            await BookingApi.request('/api/v1/bookings/availability-interests/$id/', method: 'DELETE');
            if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t('Alert cancelled', 'सूचना रद्द हुई'))));
          } catch (e) {
            if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t('Could not cancel alert: $e', 'सूचना रद्द नहीं हुई: $e'))));
          }
        }),
      ));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t('Could not request alert: $e', 'सूचना का अनुरोध नहीं हो सका: $e'))));
    } finally {
      if (mounted) setState(() => _interestSaving = false);
    }
  }

  Future<void> _changeDropTime() async {
    final value = await showTimePicker(
      context: context,
      initialTime: _dropTime,
    );
    if (value == null || !mounted) return;
    setState(() {
      _dropTime = value;
      _selectedTime = null;
    });
    await _loadSlots();
  }

  void _confirm() {
    final time = _selectedTime;
    if (time == null || !_availableSlots.contains(time)) return;
    final start = _at(time);
    final drop = _isPickupDrop ? _at(_dropTime) : null;
    if (!start.isAfter(DateTime.now())) {
      setState(() => _slotError = 'Please choose a future time.');
      return;
    }
    if (drop != null && !drop.isAfter(start)) {
      setState(() => _slotError = 'Drop-off time must be after pickup time.');
      return;
    }
    Navigator.of(context).pop(
      BookingScheduleResult(
        scheduledAt: start,
        dropScheduledAt: drop,
        categoryAnswers: Map<String, dynamic>.from(_categoryAnswers),
      ),
    );
  }

  void _backToDate() {
    if (_updatingPreference) return;
    _slotRequest++;
    setState(() {
      _page = 0;
      _checking = false;
      _slotError = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final datePage = _page == 0;

    final today = DateUtils.dateOnly(DateTime.now());
    final last = DateUtils.addDaysToDate(today, 90);
    final selected = _selectedDate.isBefore(today) ? today : _selectedDate.isAfter(last) ? last : _selectedDate;
    final day = DateFormat('EEE, d MMM yyyy').format(selected);
    final slot = _selectedTime?.format(context);
    final now = DateTime.now();
    final start = _selectedTime == null ? null : _at(_selectedTime!);
    final shortNotice = !_checking && start != null && start.isAfter(now) &&
        start.difference(now) <= const Duration(hours: 24);
    final when = [
      MaterialLocalizations.of(context).formatMediumDate(selected),
      if (!datePage && slot != null && !_checking) slot,
      if (!datePage && slot != null && !_checking && _isPickupDrop)
        t('Drop-off ${_dropTime.format(context)}', 'ड्रॉप-ऑफ़ ${_dropTime.format(context)}'),
    ].join(' · ');
    return PopScope(
      canPop: datePage && !_updatingPreference,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !datePage) _backToDate();
      },
      child: Scaffold(
        backgroundColor: Colors.white,
        appBar: CustomerUi.bar(
          datePage ? t('Choose date', 'तारीख चुनें') : t('Choose time', 'समय चुनें'),
          leading: BackButton(onPressed: () {
            if (datePage) {
              Navigator.maybePop(context);
            } else {
              _backToDate();
            }
          }),
        ),
        body: SafeArea(child: CustomerUi.frame(Column(children: [
          Expanded(child: ListView(
            key: ValueKey(_page), padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
            children: [
              TweenAnimationBuilder<double>(
                duration: CustomerUi.motion(context, 240), curve: Curves.easeOutCubic,
                tween: Tween(end: datePage ? .5 : 1.0),
                builder: (_, value, _) => LinearProgressIndicator(
                  value: value, backgroundColor: CustomerUi.wash, color: CustomerUi.accent,
                  minHeight: 4, borderRadius: BorderRadius.circular(6),
                ),
              ),
              const SizedBox(height: 18),
              Text(widget.serviceTitle ?? t('Service appointment', 'सेवा का समय'),
                  style: CustomerUi.heading),
              const SizedBox(height: 5),
              Text(datePage
                  ? t('Select a date to see available times.', 'उपलब्ध समय देखने के लिए तारीख चुनें।')
                  : t('Choose an available time below.', 'नीचे उपलब्ध समय चुनें।'),
                  style: CustomerUi.detail),
              const SizedBox(height: 14),
              if (datePage) ...[
                Wrap(spacing: 8, runSpacing: 4, children: [
                  for (final entry in [(today, t('Today', 'आज')),
                      (DateUtils.addDaysToDate(today, 1), t('Tomorrow', 'कल'))])
                    ChoiceChip(
                      label: Text(entry.$2, style: CustomerUi.title),
                      selected: DateUtils.isSameDay(selected, entry.$1),
                      selectedColor: CustomerUi.wash,
                      onSelected: (_) => setState(() {
                        _selectedDate = entry.$1;
                        _calendarVersion++;
                      }),
                    ),
                ]),
                const SizedBox(height: 8),
                CustomerPanel(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: CalendarDatePicker(
                    key: ValueKey(_calendarVersion),
                    initialDate: selected, firstDate: today, lastDate: last,
                    onDateChanged: (date) => setState(() => _selectedDate = DateUtils.dateOnly(date)),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              CustomerPanel(
                color: CustomerUi.soft, onTap: datePage ? null : _backToDate,
                child: Row(children: [
                  const Icon(Icons.calendar_month_outlined, color: CustomerUi.accent, size: 19),
                  const SizedBox(width: 10),
                  Expanded(child: Text(day, style: CustomerUi.title)),
                  if (!datePage) const Icon(Icons.edit_outlined, size: 17, color: CustomerUi.accent),
                ]),
              ),
              if (!datePage) ...[
                if (_isPickupDrop) ...[
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: _checking || _updatingPreference ? null : _changeDropTime,
                    icon: const Icon(Icons.flag_outlined, size: 18),
                    label: Text(t('Drop-off · ${_dropTime.format(context)}',
                        'ड्रॉप-ऑफ़ · ${_dropTime.format(context)}')),
                  ),
                ],
                const SizedBox(height: 16),
                if (_checking)
                  const Padding(padding: EdgeInsets.all(26), child: Center(
                    child: CircularProgressIndicator(color: CustomerUi.accent),
                  ))
                else ...[
                  if (_slotError != null)
                    Padding(padding: const EdgeInsets.only(bottom: 10),
                      child: CustomerPanel(color: CustomerUi.soft, child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(_slotError!, style: CustomerUi.detail),
                          if (_femalePreferenceUnavailable && widget.cartItemId != null)
                            TextButton(
                              onPressed: _updatingPreference ? null : _changeToNoPreference,
                              child: Text(_updatingPreference ? t('Updating…', 'अपडेट हो रहा है…')
                                  : t('Allow any eligible professional', 'किसी भी योग्य प्रोफ़ेशनल को चुनें')),
                            ),
                          if (_availableSlots.isEmpty) Wrap(spacing: 8, children: [
                            TextButton(onPressed: _updatingPreference ? null : _backToDate,
                                child: Text(t('Change date', 'तारीख बदलें'))),
                            TextButton(onPressed: _updatingPreference ? null : _loadSlots,
                                child: Text(t('Retry', 'फिर कोशिश करें'))),
                          ]),
                        ],
                      ))),
                  if (_slotOptions.isNotEmpty) ...[
                    Text(widget.excludeBookingId != null
                        ? t('Crossed-out times are unavailable.', 'कटे हुए समय उपलब्ध नहीं हैं।')
                        : t('Tap an unavailable time to request an availability alert.', 'अनुपलब्ध समय पर सूचना का अनुरोध करने के लिए टैप करें।'),
                        style: CustomerUi.detail),
                    const SizedBox(height: 10),
                    _slots(),
                    if (shortNotice) ...[
                      const SizedBox(height: 12),
                      Semantics(liveRegion: true, child: CustomerPanel(
                        color: CustomerUi.wash,
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(t('Within 24 hours · No extra fee', '24 घंटे के अंदर · कोई अतिरिक्त शुल्क नहीं'),
                              style: CustomerUi.action),
                          const SizedBox(height: 4),
                          Text(t('The visit is confirmed when a professional accepts. If no one accepts by the start time, your advance for this visit is refunded.',
                              'प्रोफ़ेशनल के स्वीकार करने पर विज़िट तय होगी। तय समय तक कोई नहीं मिला तो इस विज़िट का अग्रिम भुगतान वापस किया जाएगा।'),
                              style: CustomerUi.detail),
                        ]),
                      )),
                    ],
                  ],
                ],
              ],
            ],
          )),
          Container(
            decoration: const BoxDecoration(color: Colors.white, border: Border(top: BorderSide(color: CustomerUi.line))),
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (MediaQuery.sizeOf(context).height > 480) ...[
                Semantics(liveRegion: true, child: AnimatedSwitcher(
                  duration: CustomerUi.motion(context), child: Text(when,
                    key: ValueKey(when), textAlign: TextAlign.center, style: CustomerUi.title),
                )),
                const SizedBox(height: 8),
              ],
              FilledButton.icon(
                style: CustomerUi.primary,
                onPressed: _updatingPreference || _checking ? null : datePage ? _continueToTime
                    : _selectedTime == null ? null : _confirm,
                icon: Icon(datePage ? Icons.schedule_outlined : Icons.check_circle_outline, size: 18),
                label: Text(datePage ? t('See available times', 'उपलब्ध समय देखें')
                    : slot == null ? t('Choose a time', 'समय चुनें')
                    : t('Confirm $slot', '$slot तय करें'), textAlign: TextAlign.center),
              ),
            ]),
          ),
        ]))),
      ),
    );
  }

  Widget _slots() => LayoutBuilder(builder: (context, box) {
    final font = MediaQuery.textScalerOf(context).scale(12);
    final columns = (box.maxWidth / (font * 6.4 + 20)).floor().clamp(1, 4).toInt();
    final t = AirwayText.tr;
    final periods = [
      (t('Morning', 'सुबह'), Icons.wb_twilight_rounded, 0, 12),
      (t('Afternoon', 'दोपहर'), Icons.wb_sunny_outlined, 12, 17),
      (t('Evening', 'शाम'), Icons.nights_stay_outlined, 17, 24),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final period in periods)
        if (_slotOptions.any((slot) => slot.time.hour >= period.$3 && slot.time.hour < period.$4)) ...[
          Padding(padding: const EdgeInsets.only(top: 7, bottom: 9),
            child: Row(children: [
              Icon(period.$2, color: CustomerUi.accent, size: 17),
              const SizedBox(width: 7),
              Expanded(child: Text(period.$1, style: CustomerUi.title)),
            ]),
          ),
          Wrap(spacing: 10, runSpacing: 10, children: [
            for (final option in _slotOptions.where((slot) =>
                slot.time.hour >= period.$3 && slot.time.hour < period.$4))
              Semantics(
                selected: _selectedTime == option.time,
                enabled: option.available || (widget.excludeBookingId == null && !_interestSaving), button: true,
                child: Tooltip(
                  message: option.available ? t('Available', 'उपलब्ध')
                      : option.message.isEmpty ? t('Unavailable', 'अनुपलब्ध') : option.message,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(13),
                    onTap: _interestSaving ? null : option.available
                        ? () => setState(() {
                            _selectedTime = option.time;
                            _slotError = null;
                          })
                        : widget.excludeBookingId == null ? () => _requestAvailabilityAlert(option.time) : null,
                    child: AnimatedContainer(
                      duration: CustomerUi.motion(context),
                      width: (box.maxWidth - 10 * (columns - 1)) / columns,
                      constraints: const BoxConstraints(minHeight: 48),
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
                      decoration: BoxDecoration(
                        boxShadow: _selectedTime == option.time ? const [
                          BoxShadow(color: Color(0x35315C46), blurRadius: 10, offset: Offset(0, 3)),
                        ] : const [],
                        color: _selectedTime == option.time ? CustomerUi.accent :
                            option.available ? Colors.white : CustomerUi.soft,
                        borderRadius: BorderRadius.circular(13),
                        border: Border.all(color: _selectedTime == option.time
                            ? CustomerUi.accent : CustomerUi.line),
                      ),
                      child: Text(option.time.format(context), textAlign: TextAlign.center,
                        style: CustomerUi.action.copyWith(
                          color: _selectedTime == option.time ? Colors.white :
                              option.available ? CustomerUi.ink : CustomerUi.sub,
                          decoration: option.available ? null : TextDecoration.lineThrough,
                        )),
                    ),
                  ),
                ),
              ),
          ]),
          const SizedBox(height: 8),
        ],
    ]);
  });
}
