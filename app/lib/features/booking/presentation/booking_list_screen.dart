import 'package:airway/core/widgets/customer_ui.dart';
import 'booking_ui.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:airway/features/booking/data/booking_api.dart';
import 'package:airway/features/booking/data/booking_models.dart';
import 'package:airway/features/booking/presentation/customer_order_screen.dart';
import 'package:airway/features/booking/presentation/booking_tracking_screen.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/features/payment/data/customer_money.dart';
import 'package:airway/features/account/presentation/payment_options_screen.dart';

class BookingListScreen extends StatefulWidget {
  final VoidCallback? onBookNew;
  final VoidCallback? onBack;
  const BookingListScreen({super.key, this.onBookNew, this.onBack});
  @override
  State<BookingListScreen> createState() => _BookingListScreenState();
}

class _BookingListScreenState extends State<BookingListScreen> {
  static const green = CustomerUi.accent;
  static const sub = CustomerUi.sub;
  static const line = CustomerUi.line;
  final _search = TextEditingController();
  final _scroll = ScrollController();
  List<_Visit> _visits = [];
  String _filter = 'all';
  bool _loading = false;
  bool _searching = false;
  bool _ordersUnavailable = false;
  bool _bookingsUnavailable = false;
  bool _opening = false;
  bool _reloadAfterOpen = false;

  @override
  void initState() {
    super.initState();
    loadBookings();
  }

  @override
  void dispose() {
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> loadBookings() async {
    if (_loading) return;
    setState(() => _loading = true);

    // One endpoint may still work if the other is unavailable. Never turn
    // child bookings into standalone cards, even during a partial outage.
    Future<T?> read<T>(Future<T> Function() request) async {
      try {
        return await request();
      } catch (_) {
        return null;
      }
    }
    final orderRead = read(() => BookingApi.listOrders());
    final bookings = await read(() => BookingApi.listBookings());
    final orders = await orderRead;
    if (!mounted) return;
    final visits = <_Visit>[
      if (orders != null)
        for (final order in orders) _Visit.order(order),
      if (bookings != null)
        for (final booking in bookings)
          if (booking.orderId == null) _Visit.single(booking),
    ]..sort(_Visit.compare);
    setState(() {
      _ordersUnavailable = orders == null;
      _bookingsUnavailable = bookings == null;
      _visits = visits;
      _loading = false;
    });
    if (_reloadAfterOpen) {
      _reloadAfterOpen = false;
      await loadBookings();
    }
  }

  Color statusColor(String status) {
    switch (status.toLowerCase()) {
      case BookingStatus.completed:
      case 'paid': return const Color(0xFF2E7D52);
      case BookingStatus.cancelled:
      case BookingStatus.disputed:
      case 'failed':
      case 'refunded': return const Color(0xFFB42318);
      case BookingStatus.inProgress: return CustomerUi.amber;
      case 'partially_completed': return const Color(0xFF2E7D52);
      case 'partially_cancelled': return CustomerUi.amber;
      default: return green;
    }
  }

  String localizedStatus(String status) {
    switch (status) {
      case BookingStatus.completed: return AirwayText.tr('Completed', 'पूर्ण');
      case BookingStatus.cancelled: return AirwayText.tr('Cancelled', 'रद्द');
      case BookingStatus.disputed: return AirwayText.tr('Disputed', 'विवादित');
      case BookingStatus.inProgress: return AirwayText.tr('In progress', 'जारी');
      case BookingStatus.pending: return AirwayText.tr('Pending', 'लंबित');
      case BookingStatus.confirmed: return AirwayText.tr('Confirmed', 'पुष्ट');
      case BookingStatus.assigned: return AirwayText.tr('Assigned', 'असाइन');
      case 'paid': return AirwayText.tr('Paid', 'भुगतान हो गया');
      case 'refunded': return AirwayText.tr('Refunded', 'रिफंड हो गया');
      case 'failed': return AirwayText.tr('Payment failed', 'भुगतान विफल');
      case 'partially_completed': return AirwayText.tr('Partially completed', 'आंशिक रूप से पूरी');
      case 'partially_cancelled': return AirwayText.tr('Partially cancelled', 'आंशिक रूप से रद्द');
      default: return BookingStatus.display(status);
    }
  }

  void _goBack() {
    if (widget.onBack != null) {
      widget.onBack!();
    } else {
      Navigator.maybePop(context);
    }
  }

  Future<void> _open(Widget screen) async {
    if (_opening) return;
    _opening = true;
    FocusScope.of(context).unfocus();
    try {
      await Navigator.push<void>(context, MaterialPageRoute(builder: (_) => screen));
    } finally {
      _opening = false;
      if (mounted) {
        if (_loading) {
          _reloadAfterOpen = true;
        } else {
          await loadBookings();
        }
      }
    }
  }

  void _update({String? filter, bool clear = false}) {
    if (filter != null) FocusScope.of(context).unfocus();
    if (clear) _search.clear();
    setState(() => _filter = filter ?? _filter);
    if (_scroll.hasClients && _scroll.offset > 0) _scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final query = _search.text.trim().toLowerCase();
    final matches = _visits.where((v) => v.matches(query)).toList();
    final tabs = [
      ('all', t('All', 'सभी')),
      ('active', t('Active', 'चालू')),
      ('history', t('History', 'इतिहास')),
      if (_filter == 'review' || _visits.any((visit) => visit.needsReview))
        ('review', t('To review', 'जाँचें')),
    ];
    final visible = matches.where((v) => v.inTab(_filter)).toList();
    final unavailable = _ordersUnavailable || _bookingsUnavailable;
    final failed = _ordersUnavailable && _bookingsUnavailable;
    final isFiltered = _filter != 'all' || query.isNotEmpty;
    return Scaffold(
      backgroundColor: CustomerUi.soft,
      appBar: CustomerUi.bar(t('My Bookings', 'मेरी बुकिंग'),
        leading: IconButton(
          tooltip: t('Back', 'वापस'), icon: const Icon(Icons.arrow_back_rounded), onPressed: _goBack,
        ),
        actions: [
          IconButton(
            tooltip: t('Payments & refunds', 'भुगतान और रिफ़ंड'),
            onPressed: () => _open(const PaymentOptionsScreen()),
            icon: const Icon(Icons.receipt_long_outlined, size: 21),
          ),
          if (_visits.isNotEmpty || _searching)
            IconButton(
              tooltip: _searching ? t('Close search', 'खोज बंद करें') : t('Search bookings', 'बुकिंग खोजें'),
              onPressed: () {
                _searching = !_searching;
                _update(clear: !_searching);
              },
              icon: Icon(_searching ? Icons.close_rounded : Icons.search_rounded, size: 22),
            ),
          if (widget.onBookNew != null && _visits.isNotEmpty)
            IconButton(tooltip: t('Book a service', 'सेवा बुक करें'),
              onPressed: widget.onBookNew, icon: const Icon(Icons.add_circle_outline_rounded, size: 22)),
        ],
      ),
      body: SafeArea(top: false, child: CustomerUi.frame(
        _loading && _visits.isEmpty
          ? const Center(child: CircularProgressIndicator(color: green))
          : RefreshIndicator(
              onRefresh: loadBookings, color: green,
              child: ListView.builder(
                controller: _scroll,
                physics: const AlwaysScrollableScrollPhysics(),
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                itemCount: 1 + visible.length,
                itemBuilder: (context, index) {
                  if (index > 0) {
                    final visit = visible[index - 1];
                    if (visit.rank != 3 || index == 1 || visible[index - 2].rank == 3 || _filter != 'all') {
                      return _card(visit);
                    }
                    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Padding(padding: const EdgeInsets.only(top: 5, bottom: 10),
                        child: Text(t('Past bookings', 'पुरानी बुकिंग'), style: CustomerUi.title)),
                      _card(visit),
                    ]);
                  }
                  return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    if (_loading) const LinearProgressIndicator(minHeight: 2, color: green),
                    if (!failed && (_visits.isNotEmpty || isFiltered)) ...[
                      AnimatedSize(duration: CustomerUi.motion(context), alignment: Alignment.topCenter,
                        child: !_searching ? const SizedBox.shrink() : TextField(
                        autofocus: true, controller: _search, onChanged: (_) => _update(),
                        textInputAction: TextInputAction.search,
                        style: CustomerUi.title,
                        decoration: InputDecoration(
                          filled: true, fillColor: Colors.white,
                          hintText: t('Search service or order ID', 'सेवा या ऑर्डर आईडी खोजें'),
                          hintStyle: CustomerUi.detail,
                          prefixIcon: const Icon(Icons.search_rounded, color: sub, size: 21),
                          suffixIcon: _search.text.isEmpty ? null : IconButton(
                            tooltip: t('Clear search', 'खोज हटाएँ'),
                            onPressed: () => _update(clear: true),
                            icon: const Icon(Icons.close_rounded, size: 18),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: line),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: const BorderSide(color: green),
                          ),
                        ),
                      )),
                      if (_searching) const SizedBox(height: 8),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal, child: Row(children: [
                          for (final (key, label) in tabs)
                            _chip(key, label, matches.where((v) => v.inTab(key)).length),
                        ]),
                      ),
                      const SizedBox(height: 10),
                    ],
                    if (unavailable)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: CustomerPanel(color: CustomerUi.soft, child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(failed ? t('Unable to load bookings', 'बुकिंग लोड नहीं हुईं')
                                : _ordersUnavailable
                                    ? t('Grouped orders are unavailable.', 'संयुक्त ऑर्डर लोड नहीं हुए।')
                                    : t('Individual bookings are unavailable.', 'अलग बुकिंग लोड नहीं हुईं।'),
                                style: CustomerUi.title),
                            TextButton.icon(
                              onPressed: _loading ? null : loadBookings,
                              icon: const Icon(Icons.refresh_rounded, size: 17),
                              label: Text(t('Retry', 'फिर कोशिश करें')),
                            ),
                          ],
                        )),
                      ),
                    if (visible.isEmpty && !unavailable)
                      CustomerMessage(
                        icon: isFiltered ? Icons.search_off_rounded : Icons.event_note_outlined,
                        title: isFiltered ? t('No matching bookings', 'ऐसी कोई बुकिंग नहीं मिली')
                            : t('No bookings yet', 'अभी कोई बुकिंग नहीं है'),
                        detail: isFiltered ? t('Try a different service, ID or filter.',
                            'दूसरी सेवा, आईडी या फ़िल्टर आज़माएँ।')
                            : t('Your services and payment updates will appear here.',
                                'आपकी सेवाएँ और भुगतान की जानकारी यहाँ दिखेगी।'),
                        action: isFiltered ? t('Show all bookings', 'सभी बुकिंग देखें')
                            : widget.onBookNew != null ? t('Book a service', 'सेवा बुक करें') : t('Go back', 'वापस जाएँ'),
                        onPressed: isFiltered ? () => _update(filter: 'all', clear: true) :
                            (widget.onBookNew ?? _goBack),
                      ),
                    const SizedBox(height: 6),
                  ]);
                },
              ),
            ),
      )),
    );
  }

  Widget _chip(String key, String label, int count) {
    final selected = _filter == key;
    return Padding(padding: const EdgeInsets.only(right: 7), child: Semantics(
      selected: selected, button: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(24), onTap: () => _update(filter: key),
        child: Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: AnimatedContainer(
          duration: CustomerUi.motion(context), curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
          decoration: BoxDecoration(color: selected ? green : Colors.white,
              border: Border.all(color: selected ? green : line), borderRadius: BorderRadius.circular(24)),
          child: Text('$label  $count', style: CustomerUi.action.copyWith(
              color: selected ? Colors.white : sub)),
        )),
      ),
    ));
  }

  Widget _card(_Visit visit) {
    final t = AirwayText.tr;
    final order = visit.parent;
    final booking = visit.booking;
    final date = visit.date?.toLocal();
    final id = visit.id;
    final worker = booking?.assignment;
    final money = order == null ? <String, dynamic>{} : moneySummary(order);
    final status = visit.status;
    final tone = statusColor(status);
    final total = order != null ? rupees(order['total_amount']) : '₹${booking!.totalAmount.toStringAsFixed(2)}';
    final reference = order != null ? t('Order #$id', 'ऑर्डर #$id') : t('Booking #$id', 'बुकिंग #$id');
    final history = visit.category == 'history';
    final live = status == BookingStatus.inProgress;
    final checking = paise(money['checking']) > 0;
    final cash = paise(money['cash_pending']) > 0;
    final refund = hasRefund(money);
    final expired = money['checkout_expired'] == true || order?['checkout_expired'] == true;
    final review = visit.needsReview && (!live || _filter == 'review');
    final highlight = live || review;
    final color = review ? CustomerUi.amber : green;
    final action = review
        ? cash ? t('Review cash', 'नकद जाँचें') : checking ? t('Check status', 'स्थिति जाँचें')
            : t('Review payment', 'भुगतान देखें')
        : history ? t('View record', 'रिकॉर्ड देखें')
        : live || booking != null ? t('Track service', 'सेवा ट्रैक करें') : t('View booking', 'बुकिंग देखें');
    final dateLabel = date == null ? '' : [
      if (visit.createdOnly) t('Ordered', 'ऑर्डर किया'),
      if (!visit.createdOnly && DateUtils.isSameDay(date, DateTime.now())) t('Today', 'आज')
      else if (!visit.createdOnly && DateUtils.isSameDay(date, DateTime.now().add(const Duration(days: 1))))
        t('Tomorrow', 'कल')
      else DateFormat('EEE, d MMM y').format(date),
      TimeOfDay.fromDateTime(date).format(context),
    ].join(' · ');
    final titles = visit.items.map((row) => row['service_title']?.toString() ?? '')
        .where((name) => name.isNotEmpty).toList();
    final label = switch (status) {
      'expired' => t('Expired', 'समय समाप्त'),
      _ => localizedStatus(status),
    };
    return Padding(
      key: ValueKey(reference), padding: const EdgeInsets.only(bottom: 12),
      child: AnimatedContainer(
        duration: CustomerUi.motion(context),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          boxShadow: highlight ? [BoxShadow(color: color.withValues(alpha: .14),
              blurRadius: 17, offset: const Offset(0, 5))] : const [],
        ),
        child: CustomerPanel(
        padding: EdgeInsets.zero,
        onTap: id == null ? null : () {
          if (booking != null) {
            _open(BookingTrackingScreen(bookingId: booking.id, serviceTitle: booking.serviceTitle,
                initialStatus: booking.status));
          } else {
            _open(CustomerOrderScreen(orderId: id, fromBookings: true, openPayments: _filter == 'review' && review));
          }
        },
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (highlight) Container(height: 3, color: color),
          Padding(padding: const EdgeInsets.fromLTRB(14, 12, 14, 0),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Wrap(spacing: 8, runSpacing: 6, alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center, children: [
                  Text(reference, style: CustomerUi.detail),
                  BookingTag(expired && !checking && status != BookingStatus.cancelled
                      ? t('Checkout expired', 'चेकआउट समाप्त') : label,
                      tone: expired ? sub : tone),
                ]),
              const SizedBox(height: 10),
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                CustomerIcon(history ? Icons.history_rounded : live ? Icons.handyman_outlined : Icons.calendar_today_outlined),
                const SizedBox(width: 11),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(titles.length > 1 ? titles.take(2).join(' · ') : visit.title,
                      style: CustomerUi.heading, maxLines: 2, overflow: TextOverflow.ellipsis),
                  if (visit.items.length > 1)
                    Text(visit.title, style: CustomerUi.detail),
                  if (dateLabel.isNotEmpty)
                    Padding(padding: const EdgeInsets.only(top: 3), child: Text(dateLabel, style: CustomerUi.detail)),
                  if (booking?.variantTitle?.isNotEmpty == true) Text(booking!.variantTitle!, style: CustomerUi.detail),
                  if (worker != null) Padding(padding: const EdgeInsets.only(top: 6), child: Row(children: [
                    CircleAvatar(radius: 13, backgroundColor: CustomerUi.wash,
                      foregroundImage: worker.workerPhoto?.isNotEmpty == true ? NetworkImage(worker.workerPhoto!) : null,
                      onForegroundImageError: worker.workerPhoto?.isNotEmpty == true ? (_, _) {} : null,
                      child: const Icon(Icons.person_rounded, size: 15, color: green)),
                    const SizedBox(width: 7),
                    Expanded(child: Text(worker.workerName, style: CustomerUi.detail)),
                  ])),
                ])),
              ]),
              if (order != null) ...[
                const SizedBox(height: 10),
                if (!expired && status != BookingStatus.cancelled || checking || cash)
                  Text(paymentSummary(order), style: CustomerUi.action.copyWith(
                      color: visit.needsReview ? CustomerUi.amber : sub)),
                if (refund) Text(refundSummary(money), style: CustomerUi.detail),
              ],
              const SizedBox(height: 10),
              const Divider(height: 1, color: line),
            ]),
          ),
          Padding(padding: const EdgeInsets.fromLTRB(14, 12, 14, 14), child: Wrap(
            alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 10, runSpacing: 6, children: [
              Text(t('Total · $total', 'कुल · $total'), style: CustomerUi.title),
              DecoratedBox(decoration: BoxDecoration(
                color: highlight ? color : CustomerUi.wash, borderRadius: BorderRadius.circular(10)),
                child: Padding(padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
                  child: Text('$action  ›', style: CustomerUi.action.copyWith(
                    color: highlight ? Colors.white : green)),
                )),
            ],
          )),
        ]),
      )),
    );
  }
}

class _Visit {
  _Visit.single(Booking value)
      : booking = value, parent = null, id = value.id, status = value.status,
        date = value.scheduledAt, items = const [], needsReview = false,
        createdOnly = false;

  _Visit.order(Map<String, dynamic> order)
      : parent = order, booking = null,
        id = int.tryParse('${order['id']}'), items = moneyRows(order['items']) {
    final money = moneySummary(order);
    needsReview = paise(money['checking']) > 0 || paise(money['cash_pending']) > 0 ||
        (order['status'] != 'cancelled' && money['cancelled'] != true &&
            order['checkout_expired'] != true && money['checkout_expired'] != true && money['fully_paid'] != true &&
            (paise(money['due_now']) > 0 || order['ready_for_advance'] == true ||
              order['ready_for_payment'] == true || order['ready_for_balance'] == true ||
              order['ready_for_legacy_payment'] == true));
    final statuses = items.map((item) => item['status']?.toString() ?? '').toSet();
    if (statuses.isEmpty) {
      status = order['status']?.toString() ?? BookingStatus.pending;
    } else if (statuses.length == 1) {
      status = statuses.first;
    } else {
      status = [BookingStatus.inProgress, BookingStatus.completed, BookingStatus.cancelled,
          BookingStatus.assigned, BookingStatus.confirmed, BookingStatus.disputed]
          .firstWhere(statuses.contains, orElse: () => BookingStatus.pending);
      if (status == BookingStatus.completed) {
        status = 'partially_completed';
      } else if (status == BookingStatus.cancelled) {
        status = 'partially_cancelled';
      }
    }

    final active = <DateTime>[];
    final upcoming = <DateTime>[];
    final all = <DateTime>[];
    for (final item in items) {
      final start = DateTime.tryParse('${item['scheduled_at']}');
      if (start == null) continue;
      all.add(start);
      if (item['status'] == BookingStatus.inProgress) {
        active.add(start);
      } else if (!_closed.contains(item['status'])) {
        upcoming.add(start);
      }
    }
    active.sort();
    upcoming.sort();
    all.sort();
    createdOnly = all.isEmpty;
    date = active.firstOrNull ?? upcoming.firstOrNull ?? all.lastOrNull ??
        DateTime.tryParse('${order['created_at']}');
  }

  static const _closed = {BookingStatus.completed, BookingStatus.cancelled,
      BookingStatus.disputed, 'refunded', 'failed', 'closed', 'expired'};
  final Map<String, dynamic>? parent;
  final Booking? booking;
  final List<Map<String, dynamic>> items;
  final int? id;
  late String status;
  late final DateTime? date;
  late final bool createdOnly;
  late final bool needsReview;

  String get title => booking?.serviceTitle ??
      (items.length > 1
          ? AirwayText.tr('${items.length} services', '${items.length} सेवाएँ')
          : items.firstOrNull?['service_title']?.toString() ?? AirwayText.tr('Service', 'सेवा'));

  // Payment attention is independent of whether a visit is upcoming or finished.
  bool inTab(String key) => key == 'all' || (key == 'review' ? needsReview : key == 'active' ? category != 'history' : category == key);

  String get category {
    if (status == BookingStatus.inProgress) return 'in_progress';
    if (parent?['checkout_expired'] == true ||
        (parent != null && moneySummary(parent!)['checkout_expired'] == true)) return 'history';
    if (items.isNotEmpty) return items.every((row) => _closed.contains(row['status'])) ? 'history' : 'upcoming';
    return _closed.contains(status) ? 'history' : 'upcoming';
  }

  bool matches(String query) {
    if (query.isEmpty) return true;
    return [
      '#$id', title, booking?.variantTitle, booking?.assignment?.workerName,
      for (final item in items) ...[
        item['service_title'], item['variant_title'], '#${item['booking_id']}',
      ],
    ].whereType<String>().any((value) => value.toLowerCase().contains(query));
  }

  int get rank => category == 'in_progress' ? 0 : needsReview ? 1 : category == 'history' ? 3 : 2;

  static int compare(_Visit a, _Visit b) {
    final byRank = a.rank.compareTo(b.rank);
    if (byRank != 0) return byRank;
    final byTime = (a.date?.millisecondsSinceEpoch ?? 0).compareTo(b.date?.millisecondsSinceEpoch ?? 0);
    if (byTime == 0) return (b.id ?? 0).compareTo(a.id ?? 0);
    return a.rank == 3 ? -byTime : byTime;
  }
}
