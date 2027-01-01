import 'package:airway/core/widgets/customer_ui.dart';
import 'package:airway/features/booking/presentation/customer_order_screen.dart';
import 'package:airway/features/booking/presentation/booking_tracking_screen.dart';
import 'package:airway/features/worker/presentation/job_offers_screen.dart';
import 'package:airway/features/worker/presentation/offer_highlights.dart';
import 'package:flutter/material.dart' hide Notification;
import 'package:airway/core/localization/airway_text.dart';
import 'package:intl/intl.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/features/notification/data/notification_models.dart';
import 'package:airway/features/notification/data/notification_api.dart';
import 'package:airway/features/payment/presentation/payment_result_screen.dart';

class NotificationListScreen extends StatefulWidget {
  const NotificationListScreen({super.key, this.workerMode = false, this.canOpenHome = false});
  final bool canOpenHome;
  final bool workerMode;

  @override
  State<NotificationListScreen> createState() => _NotificationListScreenState();
}

class _NotificationListScreenState extends State<NotificationListScreen> {
  List<Notification> _notifications = [];
  final Set<int> _deletingIds = <int>{};
  final Set<int> _locallyDeletedIds = <int>{};
  bool _loading = true;
  String? _error;
  bool _markingAll = false;
  bool _opening = false;
  int _filter = 0;
  int _generation = 0;
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  int get _unreadCount => _notifications.where((item) => !item.isRead).length;

  @override
  void initState() {
    super.initState();
    _loadNotifications();
  }

  Future<void> _loadNotifications({bool showLoader = true}) async {
    final generation = ++_generation;
    if (mounted) {
      setState(() {
        if (showLoader) _loading = true;
        _error = null;
      });
    }
    try {
      final notifications = await NotificationApi.listNotifications();
      if (mounted && generation == _generation) {
        setState(() {
          // A refresh that started before a swipe must not reinsert an item
          // whose DELETE request has since succeeded.
          _notifications = notifications
              .where((item) =>
                  !_locallyDeletedIds.contains(item.id) &&
                  !_deletingIds.contains(item.id))
              .toList();
        });
      }
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() => _error = AirwayText.tr(
            'Could not refresh notifications.', 'सूचनाएँ रीफ़्रेश नहीं हुईं।'));
      }
    } finally {
      if (mounted && generation == _generation) setState(() => _loading = false);
    }
  }

  Future<void> _markAllRead() async {
    if (_markingAll || _unreadCount == 0) return;
    setState(() => _markingAll = true);
    try {
      await NotificationApi.markAllRead();
      if (!mounted) return;
      setState(() {
        _notifications = _notifications.map((item) => _copyRead(item)).toList();
      });
    } catch (_) {
      if (mounted) _message(AirwayText.tr('Could not mark all as read.', 'सभी को पढ़ा हुआ नहीं कर पाए।'));
    } finally {
      if (mounted) setState(() => _markingAll = false);
    }
  }

  Notification _copyRead(Notification item) => Notification(
    id: item.id,
    type: item.type,
    title: item.title,
    body: item.body,
    channel: item.channel,
    isRead: true,
    readAt: item.readAt ?? DateTime.now(),
    createdAt: item.createdAt,
    data: item.data,
    bookingId: item.bookingId,
  );

  Future<void> _markRead(Notification item) async {
    if (item.isRead) return;
    setState(() {
      final index = _notifications.indexWhere((n) => n.id == item.id);
      if (index >= 0) _notifications[index] = _copyRead(item);
    });
    try {
      await NotificationApi.markRead(item.id);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        final index = _notifications.indexWhere((n) => n.id == item.id);
        if (index >= 0) _notifications[index] = item;
      });
      _message(AirwayText.tr('Could not update this notification.', 'सूचना अपडेट नहीं हुई।'));
    }
  }

  Future<void> _delete(Notification item) async {
    if (_deletingIds.contains(item.id) ||
        _locallyDeletedIds.contains(item.id)) {
      return;
    }

    // Remove immutably and immediately. Keep a tombstone so an overlapping
    // refresh cannot make the card reappear while DELETE is in flight.
    setState(() {
      _deletingIds.add(item.id);
      _notifications = _notifications
          .where((notification) => notification.id != item.id)
          .toList();
    });

    try {
      await NotificationApi.deleteNotification(item.id);
      if (!mounted) return;
      setState(() {
        _deletingIds.remove(item.id);
        _locallyDeletedIds.add(item.id);
      });
    } catch (_) {
      if (!mounted) return;

      // A timeout can happen after the server committed the DELETE. Reconcile
      // with the server before restoring the card, so a successful deletion
      // is never shown as a failure just because its response was lost.
      var stillExists = true;
      try {
        final latest = await NotificationApi.listNotifications();
        stillExists = latest.any((notification) => notification.id == item.id);
      } catch (_) {
        // If reconciliation is also offline, restore locally and let the user
        // retry; the next normal refresh will resolve the server state.
      }
      if (!mounted) return;

      if (!stillExists) {
        setState(() {
          _deletingIds.remove(item.id);
          _locallyDeletedIds.add(item.id);
          _notifications = _notifications
              .where((notification) => notification.id != item.id)
              .toList();
        });
        return;
      }

      setState(() {
        _deletingIds.remove(item.id);
        // Restore only this notification; do not overwrite other changes
        // that may have happened while the request was in flight.
        if (!_notifications.any((notification) => notification.id == item.id)) {
          _notifications = [..._notifications, item]
            ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
        }
      });
      _message(AirwayText.tr('Could not delete notification. Please try again.', 'सूचना नहीं हट सकी। फिर कोशिश करें।'));
    }
  }

  void _message(String value) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(value), behavior: SnackBarBehavior.floating),
    );
  }

  bool _payment(Notification item) => item.type.startsWith('payment_') ||
      item.type == NotificationType.walletCredit || item.data?['payment_stage'] != null ||
      item.data?['refund_id'] != null || item.data?['payment_id'] != null;

  bool _offer(Notification item) => item.type.startsWith('worker_offer');
  bool _visit(Notification item) => item.bookingId != null || item.data?['order_id'] != null ||
      item.type.startsWith('booking_') || _offer(item);

  Future<void> _openNotification(Notification item) async {
    if (_opening) return;
    _opening = true;
    try {
      final read = _markRead(item);
      final order = int.tryParse('${item.data?['order_id']}');
      final booking = item.bookingId;
      if (!widget.workerMode && widget.canOpenHome && booking != null && item.data?['retired'] != true &&
          const {'worker_arrival', 'service_start_otp', 'service_completion_otp'}.contains(item.data?['purpose'])) {
        await read;
        if (mounted && ModalRoute.of(context)?.isCurrent == true) Navigator.pop(context, booking);
        return;
      }
      final workerNotice = item.type.startsWith('worker_') || _offer(item);
      Widget? screen;
      if (_offer(item) && widget.workerMode) {
        screen = JobOffersScreen(focusOfferId: int.tryParse('${item.data?['offer_id']}'));
      } else if (!widget.workerMode && !workerNotice) {
        if (order != null) {
          screen = CustomerOrderScreen(orderId: order, openPayments: _payment(item));
        } else if (booking != null) {
          screen = _payment(item) ? PaymentResultScreen(
            bookingId: booking, paymentId: int.tryParse('${item.data?['payment_id']}'),
          )
              : BookingTrackingScreen(bookingId: booking,
                  serviceTitle: item.data?['service_title']?.toString() ?? AirwayText.tr('Your service', 'आपकी सेवा'));
        }
      }
      final page = screen;
      if (page != null) {
        if (page is JobOffersScreen) {
          final id = await Navigator.of(context).push<int>(MaterialPageRoute(builder: (_) => page));
          if (mounted && id != null && widget.canOpenHome) {
            Navigator.pop(context, id);
            return;
          }
        } else {
          await Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));
        }
      } else {
        await showModalBottomSheet<void>(context: context, showDragHandle: true, useSafeArea: true,
          isScrollControlled: true, backgroundColor: Colors.white, constraints: const BoxConstraints(maxWidth: 540),
          builder: (ctx) => SafeArea(top: false, child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(item.title, style: CustomerUi.page),
              const SizedBox(height: 6),
              Text(DateFormat('d MMM yyyy · h:mm a').format(item.createdAt.toLocal()), style: CustomerUi.detail),
              const SizedBox(height: 16),
              Text(item.body, style: CustomerUi.detail.copyWith(color: CustomerUi.ink, fontSize: 14)),
              const SizedBox(height: 20),
              FilledButton(onPressed: () => Navigator.pop(ctx), child: Text(AirwayText.tr('Done', 'ठीक है'))),
            ]),
          )));
      }
      await read;
      if (mounted && page != null) await _loadNotifications(showLoader: false);
    } finally {
      _opening = false;
    }
  }

  String _sectionLabel(DateTime date) {
    final t = AirwayText.tr;
    final day = date.toLocal();
    final now = DateTime.now();
    if (DateUtils.isSameDay(day, now)) return t('Today', 'आज');
    if (DateUtils.isSameDay(day, DateTime(now.year, now.month, now.day - 1))) return t('Yesterday', 'कल');
    return MaterialLocalizations.of(context).formatMediumDate(day);
  }

  IconData _icon(String type) {
    switch (type) {
      case NotificationType.bookingConfirmed: return Icons.event_available_rounded;
      case NotificationType.bookingAssigned: return Icons.person_pin_circle_outlined;
      case NotificationType.bookingStarted: return Icons.play_circle_outline_rounded;
      case NotificationType.bookingCompleted: return Icons.task_alt_rounded;
      case NotificationType.bookingCancelled: return Icons.event_busy_rounded;
      case NotificationType.paymentSuccess: return Icons.payments_outlined;
      case NotificationType.walletCredit: return Icons.account_balance_wallet_outlined;
      case NotificationType.workerOffer: return Icons.work_outline_rounded;
      case NotificationType.workerOfferWithdrawn:
      case NotificationType.workerOfferExpired: return Icons.work_off_outlined;
      case NotificationType.referralReward:
      case NotificationType.workerBonus: return Icons.card_giftcard_rounded;
      case NotificationType.systemAnnouncement: return Icons.campaign_outlined;
      default: return Icons.notifications_active_outlined;
    }
  }

  Color _iconColor(String type) {
    if (type == NotificationType.paymentSuccess || type == NotificationType.walletCredit) {
      return const Color(0xFF16845B);
    }
    if (type == NotificationType.bookingCancelled || type == NotificationType.workerOfferExpired) {
      return AirwayColors.error;
    }
    return AirwayColors.primary;
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final count = _unreadCount;
    final labels = [
      t('All', 'सभी'), t('Unread', 'अपठित'),
      widget.workerMode ? t('Jobs', 'काम') : t('Bookings', 'बुकिंग'),
      t('Payments', 'भुगतान'),
    ];
    final items = _notifications.where((item) => switch (_filter) {
      1 => !item.isRead,
      2 => _visit(item),
      3 => _payment(item),
      _ => true,
    }).toList();
    return Scaffold(
      backgroundColor: CustomerUi.soft,
      appBar: CustomerUi.bar(t('Notifications', 'सूचनाएँ'), actions: [
        IconButton(onPressed: _loading ? null : () => _loadNotifications(showLoader: false),
          tooltip: t('Refresh', 'रीफ़्रेश करें'), icon: const Icon(Icons.refresh_rounded, size: 21)),
      ]),
      body: SafeArea(top: false, child: CustomerUi.frame(RefreshIndicator(
        onRefresh: () => _loadNotifications(showLoader: false),
        child: ListView.builder(
          controller: _scroll, physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 26),
          itemCount: items.length + 1,
          itemBuilder: (_, index) {
            if (index == 0) {
              return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    AnimatedSwitcher(duration: CustomerUi.motion(context),
                      child: Text(_loading ? t('Loading updates…', 'सूचनाएँ लोड हो रही हैं…')
                          : _error != null && _notifications.isEmpty ? t('Inbox', 'इनबॉक्स')
                          : count == 0 ? t('All caught up', 'सभी सूचनाएँ पढ़ लीं')
                          : t('$count unread', '$count अपठित'), key: ValueKey(count), style: CustomerUi.heading)),
                    if (count > 0)
                      TextButton.icon(onPressed: _markingAll ? null : _markAllRead,
                        icon: _markingAll ? const SizedBox.square(dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.done_all_rounded, size: 18),
                        label: Text(t('Mark all read', 'सभी पढ़ी गईं'))),
                  ]),
                const SizedBox(height: 6),
                SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(children: [
                  for (var i = 0; i < labels.length; i++)
                    Padding(padding: const EdgeInsets.only(right: 7), child: ChoiceChip(
                      selected: _filter == i, showCheckmark: false, side: BorderSide.none,
                      selectedColor: CustomerUi.accent, backgroundColor: Colors.white,
                      labelStyle: CustomerUi.title.copyWith(fontSize: 12,
                          color: _filter == i ? Colors.white : CustomerUi.sub),
                      label: Text(labels[i]), onSelected: (_) => setState(() => _filter = i),
                    )),
                ])),
                const SizedBox(height: 10),
                if (_loading) const LinearProgressIndicator(minHeight: 2)
                else if (_error != null)
                  CustomerPanel(child: Column(children: [
                    Text(_error!, style: CustomerUi.title),
                    TextButton(onPressed: () => _loadNotifications(),
                        child: Text(t('Try again', 'फिर कोशिश करें'))),
                  ]))
                else if (items.isEmpty)
                  Padding(padding: const EdgeInsets.symmetric(vertical: 52), child: Column(children: [
                    const CustomerIcon(Icons.notifications_none_rounded),
                    const SizedBox(height: 12),
                    Text(_filter == 1 ? t('No unread updates', 'सभी सूचनाएँ पढ़ लीं')
                        : t('No updates here yet', 'यहाँ अभी कोई सूचना नहीं है'), style: CustomerUi.heading),
                    if (_filter != 0) TextButton(onPressed: () => setState(() => _filter = 0),
                        child: Text(t('View all', 'सभी देखें'))),
                  ])),
              ]);
            }
            final item = items[index - 1];
            final first = index == 1 || !DateUtils.isSameDay(
                items[index - 2].createdAt.toLocal(), item.createdAt.toLocal());
            return Column(key: ValueKey(item.id), crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (first) Padding(padding: const EdgeInsets.fromLTRB(2, 7, 0, 9),
                  child: Text(_sectionLabel(item.createdAt), style: CustomerUi.title)),
              _card(item),
            ]);
          },
        ),
      ))),
    );
  }

  Widget _card(Notification item) {
    final t = AirwayText.tr;
    final unread = !item.isRead;
    final tint = _iconColor(item.type);
    final otp = const {'service_start_otp', 'service_completion_otp'}.contains(item.data?['purpose']);
    final time = TimeOfDay.fromDateTime(item.createdAt.toLocal()).format(context);
    return Padding(padding: const EdgeInsets.only(bottom: 9), child: Dismissible(
      key: ValueKey(item.id), direction: DismissDirection.endToStart,
      onDismissed: (_) => _delete(item),
      background: Container(alignment: Alignment.centerRight, padding: const EdgeInsets.only(right: 24),
          decoration: BoxDecoration(color: AirwayColors.error, borderRadius: BorderRadius.circular(16)),
          child: const Icon(Icons.delete_outline_rounded, color: Colors.white)),
      child: AnimatedContainer(duration: CustomerUi.motion(context),
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(16),
          border: Border.all(color: unread ? tint.withValues(alpha: .32) : CustomerUi.line),
          boxShadow: unread ? [BoxShadow(color: tint.withValues(alpha: .08),
            blurRadius: 12, offset: const Offset(0, 3))] : const []),
        child: Material(color: Colors.white, borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias, child: InkWell(onTap: () => _openNotification(item),
            child: Padding(padding: const EdgeInsets.all(13),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                CircleAvatar(radius: 18, backgroundColor: tint.withValues(alpha: .09),
                  child: Icon(otp ? Icons.lock_outline_rounded : _icon(item.type), color: tint, size: 19)),
                const SizedBox(width: 11),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    if (unread) ...[Icon(Icons.circle, size: 7, color: tint,
                      semanticLabel: t('Unread', 'अपठित')), const SizedBox(width: 5)],
                    Expanded(child: Text(_payment(item) ? t('Payment', 'भुगतान') : _offer(item)
                        ? t('Work', 'काम') : _visit(item) ? t('Booking', 'बुकिंग') : 'AIRway',
                        style: CustomerUi.action.copyWith(color: tint, fontSize: 11.5))),
                    Text(time, style: CustomerUi.detail.copyWith(fontSize: 11)),
                  ]),
                  const SizedBox(height: 5),
                  Text(item.title, style: CustomerUi.title.copyWith(fontWeight: unread ? FontWeight.w800 : FontWeight.w600)),
                  if (item.type == NotificationType.workerOffer && item.data?['worker_payout'] != null)
                    JobPay(item.data!['worker_payout'], animate: unread,
                        rewards: int.tryParse('${item.data?['eligible_reward_jobs']}') ?? 0),
                  if (item.body.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(otp && item.data?['retired'] != true ? t('View the current code on Home during your visit.',
                        'सेवा के दौरान मौजूदा कोड होम पर देखें।') : item.body, style: CustomerUi.detail,
                        maxLines: 3, overflow: TextOverflow.ellipsis),
                  ],
                ])),
                const SizedBox(width: 4),
                const Icon(Icons.chevron_right_rounded, size: 17, color: CustomerUi.sub),
              ]),
            ),
          )),
      ),
    ));
  }
}
