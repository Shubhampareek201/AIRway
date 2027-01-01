import 'package:flutter/material.dart';
import 'package:airway/features/location/presentation/address_picker_screen.dart';
import 'package:airway/features/location/presentation/location_widgets.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/core/widgets/customer_ui.dart';
import 'package:airway/core/network/auth_api.dart';
import 'package:intl/intl.dart';
import 'package:airway/features/booking/data/booking_api.dart';
import 'package:airway/features/payment/data/customer_money.dart';
import 'package:airway/features/booking/presentation/customer_order_screen.dart';
import 'package:airway/features/booking/presentation/booking_schedule_screen.dart';
import 'package:airway/features/booking/presentation/customer_cart_badge.dart';
import 'package:airway/features/booking/presentation/cart_item_preferences_screen.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/features/wallet/wallet_policy.dart';

class CustomerCartScreen extends StatefulWidget {
  const CustomerCartScreen({super.key});
  @override
  State<CustomerCartScreen> createState() => _CustomerCartScreenState();
}

class _CustomerCartScreenState extends State<CustomerCartScreen> {
  static const accent = AirwayColors.primary;
  static const sub = CustomerUi.sub;
  static const bg = AirwayColors.background;
  static const pale = AirwayColors.primarySoft;
  static const line = CustomerUi.line;

  Map<String, dynamic>? cart;
  bool loading = true;
  bool busy = false;
  String? error;
  String _scheduleMode = 'separate';
  final Map<int, DateTime> dates = {};
  final Map<int, TimeOfDay> times = {};
  final Map<int, TimeOfDay> dropTimes = {};
  final Set<int> _slotConfirmed = {};
  final Set<int> _expandedItems = {};
  List<Map<String, dynamic>> addresses = [];
  final TextEditingController _sharedGroupMessageController = TextEditingController();
  final Map<int, TextEditingController> _separateGroupMessageControllers = {};

  TextEditingController _messageControllerFor(int itemId) {
    return _separateGroupMessageControllers.putIfAbsent(
      itemId, () => TextEditingController(),
    );
  }

  @override
  void initState() {
    super.initState();
    loadCart();
  }

  @override
  void dispose() {
    _sharedGroupMessageController.dispose();
    for (final controller in _separateGroupMessageControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  List<Map<String, dynamic>> get items => (cart?['items'] as List? ?? [])
      .whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();

  double number(dynamic value) => double.tryParse(value?.toString() ?? '') ?? 0;

  Future<void> applyScheduleToAll(int sourceId) async {
    if (busy) return;
    var saving = false;
    final date = dates[sourceId];
    final time = times[sourceId];
    if (date == null || time == null || !_slotConfirmed.contains(sourceId)) return;

    final sourceItems = items.where((item) => item['id'] == sourceId).toList();
    final sourceUsesPickupDrop = sourceItems.isNotEmpty &&
        sourceItems.first['booking_mode'] == 'pickup_drop';
    final sourceDropTime = sourceUsesPickupDrop ? dropTimes[sourceId] : null;
    final sharedStart = DateTime(
      date.year, date.month, date.day, time.hour, time.minute,
    );

    setState(() => busy = true);
    try {
      // Validate the proposed common start against every service before
      // marking any cart line as scheduled. Checkout repeats these checks.
      for (final item in items) {
        final id = item['id'] as int;
        final mode = item['booking_mode']?.toString() ?? 'scheduled';
        TimeOfDay? targetDrop = dropTimes[id];
        if (sourceDropTime != null && mode == 'pickup_drop') {
          targetDrop = sourceDropTime;
        }
        DateTime? dropAt;
        if (mode == 'pickup_drop') {
          if (targetDrop == null) {
            throw Exception(
              'Choose a drop-off time for ${item['service_title'] ?? 'this service'} first.',
            );
          }
          dropAt = DateTime(
            date.year, date.month, date.day,
            targetDrop.hour, targetDrop.minute,
          );
          if (!dropAt.isAfter(sharedStart)) {
            throw Exception(
              'Drop-off must be later than the shared pickup time for '
              '${item['service_title'] ?? 'this service'}.',
            );
          }
        }

        final serviceId = int.tryParse(item['service']?.toString() ?? '');
        final addressId = int.tryParse(cart?['address']?.toString() ?? '');
        if (serviceId == null || addressId == null) {
          throw Exception('A service or address is missing. Refresh your cart and try again.');
        }
        final availability = await BookingApi.checkSlotAvailability(
          serviceId: serviceId,
          scheduledAt: sharedStart,
          dropScheduledAt: dropAt,
          variantId: int.tryParse(item['variant']?.toString() ?? ''),
          addressId: addressId,
          quantity: int.tryParse(item['quantity']?.toString() ?? '1') ?? 1,
          bookingMode: mode,
          categoryAnswers: Map<String, dynamic>.from(
            item['category_answers'] as Map? ?? const {},
          ),
        );
        if (availability['available'] != true) {
          throw Exception(
            '${item['service_title'] ?? 'A service'} is not available at this shared time. '
            '${availability['message'] ?? 'Choose another time or schedule services separately.'}',
          );
        }
      }

      if (!mounted) return;
      saving = true;
      // Persist every validated line before showing the shared schedule
      // as saved. Checkout still performs its own final availability check.
      for (final item in items) {
        final id = item['id'] as int;
        final mode = item['booking_mode']?.toString() ?? 'scheduled';
        final drop = mode == 'pickup_drop'
            ? (sourceDropTime ?? dropTimes[id])
            : null;
        final data = <String, dynamic>{
          'scheduled_at': sharedStart.toUtc().toIso8601String(),
        };
        if (drop != null) {
          final dropAt = DateTime(
            date.year, date.month, date.day, drop.hour, drop.minute,
          );
          data['drop_scheduled_at'] = dropAt.toUtc().toIso8601String();
        }
        await BookingApi.updateCartItem(
          itemId: id,
          data: {'schedule_data': data},
        );
      }
      if (!mounted) return;
      setState(() {
        for (final item in items) {
          final id = item['id'] as int;
          dates[id] = date;
          times[id] = time;
          if (sourceDropTime != null &&
              item['booking_mode'] == 'pickup_drop') {
            dropTimes[id] = sourceDropTime;
          }
          _slotConfirmed.add(id);
        }
        busy = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr(
          'This shared time is available for every service.',
          'यह साझा समय सभी सेवाओं के लिए उपलब्ध है।',
        ))),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => busy = false);
      if (saving) {
        await loadCart();
        _notice(AirwayText.tr('Could not save all times. Review your schedule again.',
            'सभी समय सेव नहीं हुए। शेड्यूल फिर से जाँचें।'));
      } else {
        _notice(e.toString().replaceFirst('Exception: ', ''));
      }
    }
  }

  Future<void> setScheduleMode(String mode) async {
    if (mode == _scheduleMode || busy) return;
    setState(() => busy = true);
    try {
      final updatedCart = await BookingApi.updateCartScheduleMode(mode);
      if (!mounted) return;
      setState(() {
        cart = updatedCart;
        _scheduleMode = mode;
        busy = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => busy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr(
          'Could not save your scheduling preference. Please try again.',
          'शेड्यूलिंग विकल्प सेव नहीं हुआ। कृपया दोबारा कोशिश करें।',
        ))),
      );
    }
  }

  Widget scheduleModeCard() {
    final t = AirwayText.tr;
    final shared = _scheduleMode == 'same_appointment';
    return CustomerPanel(child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(t('Appointments', 'अपॉइंटमेंट'), style: CustomerUi.heading),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 4, children: [
          for (final option in [
            ('separate', t('Separate visits', 'अलग-अलग समय')),
            ('same_appointment', t('One visit', 'एक समय')),
          ])
            ChoiceChip(
              selected: _scheduleMode == option.$1,
              selectedColor: pale, backgroundColor: Colors.white,
              side: const BorderSide(color: line), checkmarkColor: accent,
              label: Text(option.$2, style: CustomerUi.action),
              onSelected: busy ? null : (_) => setScheduleMode(option.$1),
            ),
        ]),
        AnimatedSize(
          alignment: Alignment.topLeft, duration: CustomerUi.motion(context),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const SizedBox(height: 4),
            Text(shared
                ? t('Pick a time, then apply it to all services for one professional.',
                    'समय चुनें और एक ही प्रोफ़ेशनल के लिए सभी सेवाओं पर लागू करें।')
                : t('Choose a time for each service. Each visit has its own balance.',
                    'हर सेवा का समय अलग चुनें। हर अपॉइंटमेंट की शेष राशि अलग है।'),
                style: CustomerUi.detail),
            if (shared) ...[
              const SizedBox(height: 14),
              _messageField(_sharedGroupMessageController),
            ],
          ]),
        ),
      ],
    ));
  }

  Widget _messageField(TextEditingController controller) => TextField(
    controller: controller, enabled: !busy, minLines: 1, maxLines: 3, maxLength: 500,
    decoration: InputDecoration(
      hintText: AirwayText.tr('Instructions for your professional (optional)',
          'प्रोफ़ेशनल के लिए निर्देश (वैकल्पिक)'),
      hintStyle: CustomerUi.detail,
      prefixIcon: const Icon(Icons.notes_rounded, size: 19),
      counterText: '',
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
    ),
  );

  DateTime? _start(int id) {
    final day = dates[id];
    final time = times[id];
    if (day == null || time == null || !_slotConfirmed.contains(id)) return null;
    return DateTime(day.year, day.month, day.day, time.hour, time.minute);
  }

  bool _hasTime(Map<String, dynamic> item) {
    final id = item['id'] as int;
    final start = _start(id);
    if (start == null || !start.isAfter(DateTime.now())) return false;
    if (item['booking_mode'] != 'pickup_drop') return true;
    final drop = dropTimes[id];
    return drop != null &&
        drop.hour * 60 + drop.minute > start.hour * 60 + start.minute;
  }

  String _timeLabel(int id) {
    final when = _start(id)!;
    return '${DateFormat('EEE, d MMM').format(when)} · ${times[id]!.format(context)}';
  }

  // In shared mode let the customer choose the source when existing slots
  // disagree. Never overwrite a different service's time just by tapping Next.
  Future<void> _pickSharedTime(List<Map<String, dynamic>> scheduled) async {
    final t = AirwayText.tr;
    final source = await showModalBottomSheet<int>(
      context: context, showDragHandle: true, useSafeArea: true,
      builder: (sheet) => SafeArea(top: false, child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
        children: [
          Text(t('Use one time for all services', 'सभी सेवाओं के लिए एक समय चुनें'),
              style: CustomerUi.heading),
          const SizedBox(height: 6),
          Text(t('We’ll check availability before updating your visits.',
              'समय बदलने से पहले सभी सेवाओं की उपलब्धता जाँची जाएगी।'),
              style: CustomerUi.detail),
          for (final item in scheduled)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const CustomerIcon(Icons.event_available_rounded),
              title: Text(_timeLabel(item['id'] as int), style: CustomerUi.title),
              subtitle: Text([
                item['service_title']?.toString() ?? t('Service', 'सेवा'),
                if (item['booking_mode'] == 'pickup_drop')
                  t('Drop-off ${dropTimes[item['id']]!.format(context)}',
                    'ड्रॉप-ऑफ़ ${dropTimes[item['id']]!.format(context)}'),
              ].join(' · '), style: CustomerUi.detail),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.pop(sheet, item['id'] as int),
            ),
        ],
      )),
    );
    if (source != null && mounted && !busy) await applyScheduleToAll(source);
  }

  void _notice(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> loadCart() async {
    if (busy || (loading && cart != null)) return;
    dates.clear();
    times.clear();
    dropTimes.clear();
    _slotConfirmed.clear();
    setState(() { loading = true; error = null; });
    try {
      final value = await BookingApi.getCart();
      if (!mounted) return;
      _scheduleMode = (value['items'] as List? ?? []).length > 1 &&
          value['schedule_mode']?.toString() == 'same_appointment'
          ? 'same_appointment'
          : 'separate';
      CustomerCartState.updateFromCart(value);
      try {
        final rawAddresses = await BookingApi.request('/api/v1/auth/addresses/');
        final rawList = rawAddresses is List ? rawAddresses : (rawAddresses is Map ? rawAddresses['results'] : null);
        if (rawList is List) addresses = rawList.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      } catch (_) {}
      final tomorrow = DateTime.now().add(const Duration(days: 1));
      for (final row in (value['items'] as List? ?? []).whereType<Map>()) {
        final id = row['id'] as int;
        final savedSchedule = row['schedule_data'] is Map
            ? Map<String, dynamic>.from(row['schedule_data'] as Map)
            : <String, dynamic>{};
        final savedStart = DateTime.tryParse(
          savedSchedule['scheduled_at']?.toString() ?? '',
        )?.toLocal();
        final savedDrop = DateTime.tryParse(
          savedSchedule['drop_scheduled_at']?.toString() ?? '',
        )?.toLocal();
        if (savedStart != null && savedStart.isAfter(DateTime.now()) &&
            (row['booking_mode'] != 'pickup_drop' ||
              (savedDrop != null && savedDrop.isAfter(savedStart)))) {
          dates[id] = DateTime(savedStart.year, savedStart.month, savedStart.day);
          times[id] = TimeOfDay.fromDateTime(savedStart);
          _slotConfirmed.add(id);
        } else {
          dates.putIfAbsent(id, () => DateTime(tomorrow.year, tomorrow.month, tomorrow.day));
          times.putIfAbsent(id, () => const TimeOfDay(hour: 10, minute: 0));
          _slotConfirmed.remove(id);
        }
        if (savedDrop != null && savedDrop.isAfter(DateTime.now())) {
          dropTimes[id] = TimeOfDay.fromDateTime(savedDrop);
        } else {
          dropTimes.putIfAbsent(id, () => const TimeOfDay(hour: 17, minute: 0));
        }
      }
      if (mounted) setState(() { cart = value; loading = false; });
    } catch (e) {
      if (mounted) setState(() { error = e.toString(); loading = false; });
    }
  }

  Future<void> removeItem(int id, String title) async {
    if (busy) return;
    final t = AirwayText.tr;
    final remove = await showDialog<bool>(
      context: context, builder: (dialog) => AlertDialog(
        scrollable: true, title: Text(t('Remove this service?', 'यह सेवा हटाएँ?')),
        content: Text(title),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false),
              child: Text(t('Keep', 'रखें'))),
          FilledButton(onPressed: () => Navigator.pop(dialog, true),
              style: FilledButton.styleFrom(backgroundColor: AirwayColors.error),
              child: Text(t('Remove', 'हटाएँ'))),
        ],
      ),
    );
    if (remove != true || !mounted || busy) return;
    setState(() => busy = true);
    try {
      final value = await BookingApi.deleteCartItem(id);
      CustomerCartState.updateFromCart(value);
      if (mounted) setState(() {
        cart = value;
        if ((value['items'] as List? ?? []).length < 2) {
          _scheduleMode = 'separate';
        }
        dates.remove(id);
        times.remove(id);
        dropTimes.remove(id);
        _slotConfirmed.remove(id);
        _expandedItems.remove(id);
        busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => busy = false);
      _notice(t('Could not remove the service. Try again.', 'सेवा हट नहीं सकी। फिर कोशिश करें।'));
    }
  }

  Future<void> editPreferences(Map<String, dynamic> item) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => CartItemPreferencesScreen(
          cartItemId: item['id'] as int,
          serviceId: int.parse(item['service'].toString()),
          serviceTitle: item['service_title']?.toString() ?? 'Service',
          categoryAnswers: Map<String, dynamic>.from(
            item['category_answers'] as Map? ?? const {},
          ),
          initialAnswers: Map<String, dynamic>.from(
            item['form_answers'] as Map? ?? const {},
          ),
          initialNotes: item['notes']?.toString() ?? '',
          hasIssuePhoto: item['has_issue_photo'] == true,
        ),
      ),
    );
    if (saved == true && mounted) await loadCart();
  }

  Future<void> chooseSchedule(int id) async {
    Map<String, dynamic>? selectedItem;
    for (final row in items) {
      if (row['id'] == id) {
        selectedItem = row;
        break;
      }
    }
    final serviceId = int.tryParse(selectedItem?['service']?.toString() ?? '');
    final addressId = int.tryParse(cart?['address']?.toString() ?? '');
    if (selectedItem == null || serviceId == null || addressId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Select a valid service and address first.', 'पहले सही सेवा और पता चुनें।'))),
      );
      return;
    }

    final item = selectedItem;
    final previousDate = dates[id];
    final previousTime = times[id];
    final previousDrop = dropTimes[id];
    final result = await Navigator.of(context).push<BookingScheduleResult>(
      MaterialPageRoute(
        builder: (_) => BookingScheduleScreen(
          serviceTitle: item['service_title']?.toString(),
          serviceId: serviceId,
          addressId: addressId,
          variantId: int.tryParse(item['variant']?.toString() ?? ''),
          quantity: int.tryParse(item['quantity']?.toString() ?? '1') ?? 1,
          bookingMode: item['booking_mode']?.toString() ?? 'scheduled',
          categoryAnswers: Map<String, dynamic>.from(
            item['category_answers'] as Map? ?? const {},
          ),
          cartItemId: id,
          initialDate: previousDate,
          initialTime: _slotConfirmed.contains(id) ? previousTime : null,
          initialDropTime: previousDrop,
        ),
      ),
    );

    if (result == null || !mounted || busy) return;
    setState(() => busy = true);
    final scheduleData = <String, dynamic>{
      'scheduled_at': result.scheduledAt.toUtc().toIso8601String(),
    };
    if (result.dropScheduledAt != null) {
      scheduleData['drop_scheduled_at'] =
          result.dropScheduledAt!.toUtc().toIso8601String();
    }
    try {
      final updatedCart = await BookingApi.updateCartItem(
        itemId: id,
        data: {
          'category_answers': result.categoryAnswers,
          'schedule_data': scheduleData,
        },
      );
      if (!mounted) return;
      setState(() {
        cart = updatedCart;
        busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => busy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr(
          'Could not save this time. Please try again.',
          'यह समय सेव नहीं हो पाया। कृपया दोबारा कोशिश करें।',
        ))),
      );
      return;
    }
    setState(() {
      dates[id] = result.scheduledAt;
      times[id] = TimeOfDay.fromDateTime(result.scheduledAt);
      for (final row in (cart?['items'] as List? ?? []).whereType<Map>()) {
        if (row['id'] == id) {
          row['category_answers'] = Map<String, dynamic>.from(result.categoryAnswers);
          break;
        }
      }
      if (result.dropScheduledAt != null) {
        dropTimes[id] = TimeOfDay.fromDateTime(result.dropScheduledAt!);
      }
      _slotConfirmed.add(id);
    });
  }

  Future<void> checkout() async {
    if (busy || loading || items.isEmpty) return;
    final expired = items.where((item) => !_hasTime(item)).firstOrNull;
    if (expired != null) {
      _notice(AirwayText.tr('Please choose a new time for this service.',
          'इस सेवा के लिए नया समय चुनें।'));
      await chooseSchedule(expired['id'] as int);
      return;
    }
    if (cart?['address'] == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AirwayText.tr('Please select a service address first.', 'पहले सेवा का पता चुनें।'))));
      return;
    }
    setState(() => busy = true);
    try {
      final schedules = items.map((item) {
        final id = item['id'] as int;
        final date = dates[id] ?? DateTime.now().add(const Duration(days: 1));
        if (!_slotConfirmed.contains(id)) {
          throw Exception('Choose an available time slot for ${item['service_title'] ?? 'this service'}.');
        }
        final time = times[id] ?? const TimeOfDay(hour: 10, minute: 0);
        final scheduledAt = DateTime(
          date.year,
          date.month,
          date.day,
          time.hour,
          time.minute,
        );
        if (!scheduledAt.isAfter(DateTime.now())) {
          throw Exception(
            'Choose a future service time for '
            '${item['service_title']?.toString() ?? 'this service'}.',
          );
        }
        final row = <String, dynamic>{
          'cart_item_id': id,
          // Send an explicit UTC timestamp so the backend does not interpret
          // the device's local wall-clock time as server time.
          'scheduled_at': scheduledAt.toUtc().toIso8601String(),
        };
        if (_scheduleMode == 'separate') {
          final message = _separateGroupMessageControllers[id]?.text.trim() ?? '';
          if (message.isNotEmpty) row['group_message'] = message;
        }
        if (item['booking_mode'] == 'pickup_drop') {
          final drop = dropTimes[id] ?? const TimeOfDay(hour: 14, minute: 0);
          final dropScheduledAt = DateTime(
            date.year,
            date.month,
            date.day,
            drop.hour,
            drop.minute,
          );
          if (!dropScheduledAt.isAfter(scheduledAt)) {
            throw Exception(
              'Drop time must be later than pickup time for '
              '${item['service_title']?.toString() ?? 'this service'}.',
            );
          }
          row['drop_scheduled_at'] =
              dropScheduledAt.toUtc().toIso8601String();
        }
        return row;
      }).toList();
      if (_scheduleMode == 'same_appointment') {
        final appointmentTimes = schedules
            .map((row) => row['scheduled_at']?.toString())
            .toSet();
        if (appointmentTimes.length != 1) {
          throw Exception(
            'For one shared appointment, apply the same date and time to every service.',
          );
        }
      }
      final result = await BookingApi.checkoutCart(
        items: schedules,
        scheduleMode: _scheduleMode,
        groupMessage: _scheduleMode == 'same_appointment'
            ? _sharedGroupMessageController.text.trim()
            : '',
      );
      CustomerCartState.clear();
      if (!mounted) return;
      final preview = cart?['campaign_preview'];
      final changed = preview is Map && ['total_amount', 'advance_amount', 'discount_amount', 'tax_amount']
          .any((key) => result[key] != null && paise(preview[key]) != paise(result[key]));
      // Normal checkout goes straight to the existing payment review screen.
      // Keep an explicit price-change notice when the server returns new amounts.
      if (changed) {
        final t = AirwayText.tr;
        await showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => AlertDialog(
            icon: const Icon(Icons.receipt_long_outlined, color: accent, size: 36),
            scrollable: true,
            title: Text(t('Price updated', 'कीमत अपडेट हुई')),
            content: Text([
              t('Your price or offer changed at checkout. Review the updated amounts before paying.',
                  'चेकआउट पर कीमत या ऑफ़र बदल गया है। भुगतान से पहले नई राशि देखें।'),
              t('Total: ${rupees(result['total_amount'])}', 'कुल: ${rupees(result['total_amount'])}'),
              if (result['advance_amount'] != null)
                t('Advance: ${rupees(result['advance_amount'])} · Later: ${rupees(result['balance_amount'])}',
                    'अग्रिम: ${rupees(result['advance_amount'])} · बाद में: ${rupees(result['balance_amount'])}'),
              t('No payment taken yet.', 'अभी कोई भुगतान नहीं लिया गया है।'),
            ].join('\n\n')),
            actions: [FilledButton(onPressed: () => Navigator.pop(ctx),
                child: Text(t('Review updated order', 'नई राशि देखें')))],
          ),
        );
      }
      if (mounted) {
        Navigator.pushAndRemoveUntil(
          context,
          MaterialPageRoute(builder: (_) => CustomerOrderScreen(orderId: result['order_id'] as int)),
          (route) => route.isFirst,
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => busy = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AirwayText.tr('Checkout failed: $e', 'चेकआउट विफल: $e'))));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final lines = items;
    return Scaffold(
      backgroundColor: bg,
      appBar: CustomerUi.bar(t('My Cart', 'मेरी कार्ट'), actions: [
        IconButton(
          tooltip: t('Refresh cart', 'कार्ट रीफ़्रेश करें'),
          onPressed: loading || busy ? null : loadCart,
          icon: const Icon(Icons.refresh_rounded, size: 21),
        ),
        const SizedBox(width: 6),
      ]),
      body: SafeArea(top: false, child: CustomerUi.frame(
        loading ? const Center(child: CircularProgressIndicator(color: accent))
          : error != null || lines.isEmpty ? ListView(children: [
              if (error != null)
                CustomerMessage(
                  icon: Icons.cloud_off_outlined,
                  title: t('Could not load your cart', 'कार्ट लोड नहीं हुई'),
                  detail: t('Check your connection and try again.', 'कनेक्शन जाँचें और फिर कोशिश करें।'),
                  action: t('Retry', 'फिर कोशिश करें'), onPressed: loadCart,
                )
              else
                CustomerMessage(
                  icon: Icons.shopping_bag_outlined,
                  title: t('Your cart is empty', 'आपकी कार्ट खाली है'),
                  detail: t('Add a service to choose a visit and see your payment split.',
                      'समय चुनने और भुगतान की जानकारी के लिए सेवा जोड़ें।'),
                  action: t('Go back', 'वापस जाएँ'), onPressed: () => Navigator.maybePop(context),
                ),
            ])
          : cartBody(lines),
      )),
    );
  }

  Widget cartBody(List<Map<String, dynamic>> lines) {
    final t = AirwayText.tr;
    final preview = Map<String, dynamic>.from(cart?['campaign_preview'] as Map? ?? const {});
    final scheduled = <Map<String, dynamic>>[];
    final missing = <Map<String, dynamic>>[];
    for (final item in lines) {
      (_hasTime(item) ? scheduled : missing).add(item);
    }
    final shared = lines.length > 1 && _scheduleMode == 'same_appointment';
    final commonTime = missing.isEmpty &&
        scheduled.map((item) => _start(item['id'] as int)).toSet().length == 1;
    final nextPickup = missing.where((row) => row['booking_mode'] == 'pickup_drop').firstOrNull;
    final hasPickupTime = scheduled.any((row) => row['booking_mode'] == 'pickup_drop');
    final next = shared && !hasPickupTime && nextPickup != null
        ? nextPickup : missing.firstOrNull;
    final addressId = int.tryParse('${cart?['address']}');
    final priceReady = ['total_amount', 'advance_amount', 'balance_amount']
        .every((key) => parsePaise(preview[key]) != null);
    final String label;
    final VoidCallback proceed;
    if (addressId == null || !addresses.any((row) => row['id'] == addressId)) {
      label = t('Choose address', 'पता चुनें');
      proceed = () => _chooseCartAddress(null);
    } else if (shared && !commonTime && scheduled.isNotEmpty &&
        (nextPickup == null || hasPickupTime)) {
      label = t('Use one time', 'एक समय चुनें');
      proceed = () => _pickSharedTime(scheduled);
    } else if (next != null) {
      label = t('Choose time', 'समय चुनें');
      proceed = () => chooseSchedule(next['id'] as int);
    } else if (!priceReady) {
      label = t('Refresh price', 'कीमत जाँचें');
      proceed = loadCart;
    } else {
      label = t('Review & pay', 'देखें और भुगतान करें');
      proceed = checkout;
    }
    final footer = _footer(label, proceed, preview);
    final inline = MediaQuery.viewInsetsOf(context).bottom > 0 ||
        MediaQuery.sizeOf(context).height < 460 ||
        MediaQuery.textScalerOf(context).scale(14) > 21;
    return Column(children: [
      Expanded(child: RefreshIndicator(
        onRefresh: loadCart, color: accent,
        notificationPredicate: (n) => !busy && n.depth == 0,
        child: ListView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
          children: [
            addressCard(),
            if (lines.length > 1) ...[const SizedBox(height: 14), scheduleModeCard()],
            const SizedBox(height: 20),
            Wrap(alignment: WrapAlignment.spaceBetween, spacing: 10, runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(t('Your services', 'आपकी सेवाएँ'), style: CustomerUi.heading),
                Text(t('${scheduled.length}/${lines.length} scheduled',
                    '${scheduled.length}/${lines.length} समय तय'), style: CustomerUi.action),
              ],
            ),
            const SizedBox(height: 9),
            if (lines.length > 1) ...[
              TweenAnimationBuilder<double>(
                duration: CustomerUi.motion(context, 280), curve: Curves.easeOutCubic,
                tween: Tween(end: scheduled.length / lines.length),
                builder: (_, value, _) => LinearProgressIndicator(
                  value: value, minHeight: 4, color: accent, backgroundColor: pale,
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              const SizedBox(height: 12),
            ],
            for (final item in lines)
              Padding(key: ValueKey(item['id']), padding: const EdgeInsets.only(bottom: 12),
                child: itemCard(item)),
            if (lines.length > 1 && scheduled.isNotEmpty) _scheduleSummary(scheduled, shared && commonTime),
            if (priceReady) _priceSummary(preview)
            else CustomerMessage(
              icon: Icons.receipt_long_outlined, title: t('Price unavailable', 'कीमत उपलब्ध नहीं है'),
              detail: t('Refresh the estimate before placing your order.', 'ऑर्डर से पहले कीमत जाँचें।'),
              action: t('Retry', 'फिर कोशिश करें'), onPressed: () { if (!busy) loadCart(); },
            ),
            if (inline) footer,
          ],
        ),
      )),
      if (!inline) footer,
    ]);
  }

  Widget _scheduleSummary(List<Map<String, dynamic>> scheduled, bool shared) {
    final t = AirwayText.tr;
    final ordered = [...scheduled]..sort((a, b) =>
        _start(a['id'] as int)!.compareTo(_start(b['id'] as int)!));
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: CustomerPanel(color: CustomerUi.soft, padding: EdgeInsets.zero,
        child: ExpansionTile(
          shape: const Border(), collapsedShape: const Border(),
          title: Text(t('Review schedule', 'समय देखें'), style: CustomerUi.title),
          childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
          children: [
            for (final item in shared ? ordered.take(1) : ordered)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(_timeLabel(item['id'] as int), style: CustomerUi.title),
                subtitle: Text((shared ? ordered : [item])
                    .map((row) => row['service_title']).join(' · '), style: CustomerUi.detail),
              ),
          ],
        ),
      ),
    );
  }

  Widget _priceSummary(Map<String, dynamic> preview) {
    final t = AirwayText.tr;
    final terms = preview['cancellation_policy'];
    final hours = terms is Map ? int.tryParse('${terms['late_window_hours']}') ?? 0 : 0;
    final fee = terms is Map ? int.tryParse('${terms['late_fee_percent']}') ?? 0 : 0;
    final percent = double.tryParse('${preview['advance_percentage']}');
    String share(double? value) => value == null ? '' :
        ' · ${value.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '')}%';
    Widget price(String label, String amount, {bool total = false, bool saving = false}) =>
        Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: Wrap(
          alignment: WrapAlignment.spaceBetween, spacing: 10, runSpacing: 2,
          children: [
            Text(label, style: total ? CustomerUi.title : CustomerUi.detail),
            Text(amount, style: saving ? CustomerUi.action : CustomerUi.title),
          ],
        ));
    return CustomerPanel(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(t('Price summary', 'कीमत का सारांश'), style: CustomerUi.heading),
      const SizedBox(height: 10),
      price(t('Service subtotal', 'सेवा उप-योग'), rupees(preview['subtotal'] ?? cart?['subtotal'])),
      if (paise(preview['discount_amount']) > 0) ...[
        price(t('Offer savings', 'ऑफ़र की बचत'), '−${rupees(preview['discount_amount'])}', saving: true),
        for (final campaign in moneyRows(preview['applied_campaigns']))
          Text(offerLine(campaign), style: CustomerUi.action),
      ],
      price(t('Taxes', 'टैक्स'), rupees(preview['tax_amount'])),
      const Divider(color: line, height: 18),
      price(t('Order total', 'ऑर्डर कुल'), rupees(preview['total_amount']), total: true),
      const SizedBox(height: 8),
      Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: CustomerUi.soft, borderRadius: BorderRadius.circular(12)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          price(t('Online advance', 'ऑनलाइन अग्रिम') + share(percent), rupees(preview['advance_amount'])),
          price(t('Balance later', 'शेष राशि बाद में') + share(percent == null ? null : 100.0 - percent),
              rupees(preview['balance_amount'])),
          const SizedBox(height: 6),
          Text(WalletPolicy.advance, style: CustomerUi.detail),
        ]),
      ),
      const SizedBox(height: 10),
      Text(t('Offers are checked at checkout. Each appointment has its own balance.',
          'चेकआउट पर ऑफ़र जाँचे जाएँगे। हर अपॉइंटमेंट की शेष राशि अलग है।'), style: CustomerUi.detail),
      if (terms is Map && terms['same_service_day'] == true) ...[
        const SizedBox(height: 8),
        Text(t('If you cancel on the service date (IST), AIRway keeps the full advance for that service. No balance is due. If AIRway cannot find a professional, the advance is refundable.',
            'सेवा की तारीख पर (भारतीय समय) रद्द करने पर उस सेवा का पूरा अग्रिम AIRway के पास रहेगा। बाकी भुगतान नहीं देना होगा। प्रोफ़ेशनल न मिलने पर अग्रिम वापस मिलेगा।'),
            style: CustomerUi.detail.copyWith(color: CustomerUi.amber)),
      ] else if (hours > 0 && fee > 0) ...[
        const SizedBox(height: 8),
        Text(t('Cancel within $hours h of the start and $fee% of that service’s paid advance is kept.',
            'सेवा शुरू होने से पहले अंतिम $hours घंटे में रद्द करने पर उस सेवा के अग्रिम से $fee% कटेगा।'),
            style: CustomerUi.detail),
      ],
    ]));
  }

  Widget _footer(String label, VoidCallback proceed, Map<String, dynamic> preview) {
    final t = AirwayText.tr;
    final advance = parsePaise(preview['advance_amount']);
    final amount = Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(t('Online advance', 'ऑनलाइन अग्रिम'), style: CustomerUi.detail),
      const SizedBox(height: 2),
      Text(advance == null ? '—' : rupees(preview['advance_amount']), style: CustomerUi.page),
    ]);
    final button = FilledButton(
      onPressed: busy ? null : proceed,
      style: CustomerUi.primary,
      child: AnimatedSwitcher(
        duration: CustomerUi.motion(context),
        child: busy
            ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
            : Text(label, key: ValueKey(label), textAlign: TextAlign.center),
      ),
    );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: const BoxDecoration(
        color: Colors.white, border: Border(top: BorderSide(color: line)),
      ),
      child: LayoutBuilder(builder: (context, box) =>
        box.maxWidth < 300 || MediaQuery.textScalerOf(context).scale(14) > 18
          ? Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [amount, const SizedBox(height: 8), button])
          : Row(children: [Expanded(child: amount), const SizedBox(width: 8), Expanded(child: button)])),
    );
  }

  Future<void> _chooseCartAddress(Map<String, dynamic>? current) async {
    if (busy) return;
    final address = await chooseServiceAddress(context, current: current, forBooking: true);
    if (!mounted || address == null) return;
    final id = int.tryParse('${address['id']}');
    if (id == null) return;
    if (id == int.tryParse('${cart?['address']}')) {
      setState(() => addresses = [address, ...addresses.where((a) => a['id'] != id)]);
      return;
    }
    setState(() => busy = true);
    try {
      final updated = await BookingApi.updateCartAddress(id);
      if (!mounted) return;
      CustomerCartState.updateFromCart(updated);
      setState(() {
        cart = updated;
        addresses = [address, ...addresses.where((a) => a['id'] != id)];
        // Slots depend on the service area. Keep them until the server accepts the change.
        dates.clear();
        times.clear();
        dropTimes.clear();
        _slotConfirmed.clear();
      });
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(AirwayText.tr(
            'Could not change the service address. Check availability and try again.',
            'सेवा का पता नहीं बदल पाए। उपलब्धता जाँचकर फिर कोशिश करें।',
          )),
        ));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget addressCard() {
    final t = AirwayText.tr;
    final id = int.tryParse('${cart?['address']}');
    final selected = addresses.where((a) => a['id'] == id).firstOrNull;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(t('Service address', 'सेवा का पता'), style: CustomerUi.heading),
      const SizedBox(height: 12),
      if (selected == null)
        OutlinedButton.icon(
          onPressed: busy ? null : () => _chooseCartAddress(null),
          icon: const Icon(Icons.add_location_alt_outlined),
          label: Text(t('Choose an address', 'पता चुनें')),
        )
      else
        ServiceAddressCard(
          address: selected,
          onTap: busy ? null : () => _chooseCartAddress(selected),
          trailing: IconButton(
            tooltip: t('Change address', 'पता बदलें'),
            onPressed: busy ? null : () => _chooseCartAddress(selected),
            icon: const Icon(Icons.edit_location_alt_outlined, color: LocationLook.forest),
          ),
        ),
    ]);
  }

  Widget _cartPhotoPreview({
    required int itemId,
    required String? fieldKey,
    required bool issuePhoto,
  }) {
    final path = issuePhoto
        ? '/api/v1/bookings/cart/items/$itemId/issue-photo/'
        : '/api/v1/bookings/cart/items/$itemId/form-photos/${Uri.encodeComponent(fieldKey ?? '')}/';
    return FutureBuilder<Map<String, String>>(
      future: BookingApi.getAuthHeaders(),
      builder: (context, snapshot) {
        Widget child;
        if (snapshot.hasError) {
          child = const Icon(Icons.broken_image_outlined, color: sub);
        } else if (!snapshot.hasData) {
          child = const Center(child: SizedBox(
            width: 18, height: 18,
            child: CircularProgressIndicator(strokeWidth: 2, color: accent),
          ));
        } else {
          child = Image.network(
            '${AuthApi.baseUrl}$path',
            headers: snapshot.data,
            fit: BoxFit.contain,
            width: 112,
            height: 112,
            errorBuilder: (_, __, ___) => const Center(
              child: Icon(Icons.broken_image_outlined, color: sub, size: 25),
            ),
          );
        }
        return Container(
          width: 116,
          height: 116,
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: AirwayColors.surfaceVariant,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: line),
          ),
          clipBehavior: Clip.antiAlias,
          child: child,
        );
      },
    );
  }

  Widget itemCard(Map<String, dynamic> item) {
    final t = AirwayText.tr;
    final id = item['id'] as int;
    final snapshot = Map<String, dynamic>.from(item['pricing_snapshot'] ?? {});
    final addons = moneyRows(snapshot['addons']);
    final expanded = _expandedItems.contains(id);
    final scheduled = _hasTime(item);
    final quantity = item['quantity']?.toString() ?? '1';
    final unit = item['service_unit_label']?.toString() ?? '';
    final title = item['service_title']?.toString() ?? t('Service', 'सेवा');
    final pickup = item['booking_mode'] == 'pickup_drop';
    final icon = pickup ? Icons.local_shipping_outlined :
        item['booking_mode'] == 'inspection' ? Icons.fact_check_outlined : Icons.home_repair_service_outlined;
    void toggle() => setState(() {
      if (expanded) {
        _expandedItems.remove(id);
      } else {
        _expandedItems.add(id);
      }
    });

    return CustomerPanel(
      padding: EdgeInsets.zero,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 5, 10),
          child: Row(children: [
            CustomerIcon(icon),
            const SizedBox(width: 11),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: CustomerUi.title),
              if ((item['variant_title'] ?? '').toString().isNotEmpty)
                Text(item['variant_title'].toString(), style: CustomerUi.detail),
              const SizedBox(height: 3),
              Wrap(spacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
                Text(rupees(item['line_total']), style: CustomerUi.action),
                Text(unit.isNotEmpty ? '$quantity $unit' : t('Qty $quantity', 'मात्रा $quantity'),
                    style: CustomerUi.detail),
              ]),
            ])),
            IconButton(
              tooltip: t('Remove service', 'सेवा हटाएँ'),
              onPressed: busy ? null : () => removeItem(id, title),
              icon: const Icon(Icons.delete_outline_rounded, color: sub, size: 20),
            ),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Material(
            color: scheduled ? pale : CustomerUi.soft,
            borderRadius: BorderRadius.circular(12), clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: busy ? null : () => chooseSchedule(id),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
                child: Row(children: [
                  Icon(scheduled ? Icons.event_available_rounded : Icons.calendar_month_outlined,
                      color: accent, size: 19),
                  const SizedBox(width: 9),
                  Expanded(child: AnimatedSize(
                    duration: CustomerUi.motion(context), alignment: Alignment.centerLeft,
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(scheduled ? _timeLabel(id) : t('Choose date & time', 'तारीख और समय चुनें'),
                          style: CustomerUi.action),
                      if (pickup && scheduled)
                        Text(t('Drop-off ${dropTimes[id]!.format(context)}',
                            'ड्रॉप-ऑफ़ ${dropTimes[id]!.format(context)}'), style: CustomerUi.detail),
                    ]),
                  )),
                  Icon(scheduled ? Icons.edit_outlined : Icons.chevron_right_rounded,
                      color: accent, size: 17),
                ]),
              ),
            ),
          ),
        ),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 5), child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          children: [
            TextButton.icon(
              onPressed: toggle, icon: AnimatedRotation(
                turns: expanded ? .5 : 0, duration: CustomerUi.motion(context),
                child: const Icon(Icons.expand_more_rounded, size: 18, color: sub),
              ),
              label: Text(expanded ? t('Hide details', 'विवरण छिपाएँ')
                  : t('Details & notes', 'विवरण और नोट्स'), style: CustomerUi.detail),
            ),
            TextButton.icon(
              onPressed: busy ? null : () => editPreferences(item),
              icon: const Icon(Icons.tune_rounded, size: 16, color: accent),
              label: Text(t('Preferences', 'सेवा की पसंद'), style: CustomerUi.action),
            ),
          ],
        )),
        AnimatedSize(
          duration: CustomerUi.motion(context, 220), curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: !expanded ? const SizedBox.shrink() : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (item['has_issue_photo'] == true || item['has_form_photos'] == true)
                Padding(
                  padding: const EdgeInsets.fromLTRB(13, 0, 13, 11),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Padding(
                        padding: EdgeInsets.only(top: 5, right: 9),
                        child: Icon(Icons.photo_library_outlined, color: accent, size: 17),
                      ),
                      Expanded(
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            if (item['has_issue_photo'] == true)
                              _cartPhotoPreview(itemId: id, fieldKey: null, issuePhoto: true),
                            for (final key in (item['form_photo_keys'] as List? ?? const []))
                              _cartPhotoPreview(
                                itemId: id,
                                fieldKey: key.toString(),
                                issuePhoto: false,
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              Padding(padding: const EdgeInsets.fromLTRB(14, 0, 14, 14), child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  if (item['category_answers'] is Map)
                    for (final entry in (item['category_answers'] as Map).entries)
                      if (!entry.key.toString().endsWith('_id') && entry.key.toString() != 'vehicle_type' && entry.value != null && entry.value.toString().isNotEmpty)
                        Padding(padding: const EdgeInsets.only(bottom: 5), child: Text(entry.key.toString().replaceAll('_', ' ') + ': ' + entry.value.toString(), style: const TextStyle(fontSize: 11, color: sub))),
                  if (number(snapshot['visit_fee']) > 0)
                    Padding(padding: const EdgeInsets.only(top: 5), child: Text(AirwayText.tr('Inspection / visit charge: ₹${number(snapshot['visit_fee']).toStringAsFixed(2)} (included once)', 'निरीक्षण / विज़िट शुल्क: ₹${number(snapshot['visit_fee']).toStringAsFixed(2)} (एक बार शामिल)'), style: const TextStyle(fontSize: 11, color: sub, fontWeight: FontWeight.w700))),
                  if (item['notes']?.toString().trim().isNotEmpty == true)
                    Padding(padding: const EdgeInsets.only(top: 7), child: Text(AirwayText.tr('Issue description: ${item['notes']}', 'समस्या का विवरण: ${item['notes']}'), style: const TextStyle(fontSize: 11, color: sub))),
                  for (final addon in addons)
                    Text('${addon['title']} × ${addon['quantity']}', style: CustomerUi.detail),
                  if (_scheduleMode == 'separate') ...[
                    const SizedBox(height: 8),
                    _messageField(_messageControllerFor(id)),
                  ] else
                    Text(t('Use the shared instructions above for this visit.',
                        'इस विज़िट के लिए ऊपर साझा निर्देश लिखें।'), style: CustomerUi.detail),
                ],
              )),
            ],
          ),
        ),
      ]),
    );
  }
}
