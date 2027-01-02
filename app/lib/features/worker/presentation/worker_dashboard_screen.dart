import 'work_location_screen.dart';
import 'offer_highlights.dart';
import 'job_schedule.dart';
import 'package:airway/features/notification/data/job_alerts.dart';
import 'package:airway/core/widgets/airway_motion.dart';
import 'dart:async';
import 'worker_goals.dart';
import 'worker_agenda.dart';
import 'package:airway/features/worker/presentation/widgets/worker_start_otp.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:airway/features/worker/presentation/worker_ui.dart';
import 'package:airway/features/worker/presentation/widgets/worker_payout_account.dart';
import 'package:airway/features/worker/presentation/worker_earnings_overview.dart';
import 'package:airway/features/worker/presentation/worker_money.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:intl/intl.dart';
import 'package:airway/core/network/auth_api.dart';

import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/core/storage/secure_session_storage.dart';
import 'package:airway/features/welcome/presentation/welcome_screen.dart';
import 'package:airway/features/customer/presentation/customer_home_screen.dart';
import 'package:airway/features/worker/data/worker_app_api.dart';
import 'package:airway/features/worker/data/worker_api.dart';
import 'package:airway/features/worker/data/worker_models.dart';
import 'package:airway/features/worker/presentation/assigned_job_screen.dart';
import 'package:airway/features/worker/presentation/job_offers_screen.dart';
import 'package:airway/features/worker/presentation/worker_profile_edit_screen.dart';
import 'package:airway/features/worker/presentation/worker_leave_screen.dart';
import 'package:airway/features/worker/presentation/worker_availability_settings_screen.dart';
import 'package:airway/features/worker/presentation/worker_service_management_screen.dart';
import 'package:airway/features/notification/data/push_notification_service.dart';
import 'package:airway/features/notification/presentation/notification_bell_button.dart';
import 'package:airway/features/account/presentation/account_profile_screen.dart';
import 'package:airway/features/account/presentation/notification_preferences_screen.dart';
import 'package:airway/features/account/presentation/account_preferences_screen.dart';
import 'package:airway/features/account/presentation/account_deletion_screen.dart';
import 'package:airway/core/localization/airway_locale.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/features/account/presentation/legal_documents_screen.dart';
import 'package:airway/features/account/presentation/account_security_screen.dart';
import 'package:airway/features/account/presentation/help_support_screen.dart';

class WorkerDashboardScreen extends StatefulWidget {
  const WorkerDashboardScreen({super.key});

  @override
  State<WorkerDashboardScreen> createState() => _WorkerDashboardScreenState();
}

class _WorkerDashboardScreenState extends State<WorkerDashboardScreen> with WidgetsBindingObserver {
  WorkerProfile? _profile;
  List<Map<String, dynamic>> _assignedJobs = [];
  List<WorkerOffer> _offers = [];
  List<Map<String, dynamic>> _earnings = [];
  Map<String, dynamic> _earningsSummary = {};
  Map<String, dynamic> _withdrawalSummary = {};
  bool _earningsWithdrawalSubmitting = false;
  int? _earningsNextOffset;
  bool _earningsHistoryLoadingMore = false;
  Map<String, dynamic>? _missionWallet;
  bool _loading = true;
  bool _availabilitySaving = false;
  String? _error;
  String? _offersError;
  String? _jobsError;
  String? _earningsError;
  String? _missionWalletError;
  bool _missionWithdrawalSaving = false;
  bool _missionHistoryLoadingMore = false;
  String? _missionWithdrawalRequestKey;
  String? _missionWithdrawalReview;
  int _selectedTab = 0;
  DateTime? _focusDay;
  final _jobClock = JobMinuteClock();
  Timer? _offerPollTimer;
  Timer? _expiryTimer;

  void _replaceOffers(List<WorkerOffer> offers) {
    _offers = offers;
    _expiryTimer?.cancel();
    final now = DateTime.now();
    DateTime? next;
    for (final offer in offers) {
      final deadline = offer.expiresAt ?? offer.scheduledAt;
      if (offer.status != WorkerOffer.pending || deadline == null || !deadline.isAfter(now)) continue;
      if (next == null || deadline.isBefore(next)) next = deadline;
    }
    if (next != null) {
      _expiryTimer = Timer(next.difference(now), () {
        if (mounted) setState(() => _replaceOffers(_offers));
      });
    }
  }
  // Re-entering worker mode must not ring the same round again.
  static final Set<String> _seenOfferAlerts = {};
  final Set<int> _offerActionsInProgress = {};
  bool _incomingOfferDialogOpen = false;
  StreamSubscription<RemoteMessage>? _pushOpenSubscription;
  StreamSubscription<RemoteMessage>? _pushForegroundSubscription;

  final _jobSearch = TextEditingController();
  final _earningSearch = TextEditingController();
  int _jobFilter = 0;
  int _earningTab = 0;
  String? _historyStatus;
  int _payoutAccountRevision = 0;
  int _dashboardVersion = 0;
  int _offerVersion = 0;

  void _changeTab(int index) {
    FocusScope.of(context).unfocus();
    final reload = index == 2 && _selectedTab != 2;
    setState(() => _selectedTab = index);
    if (reload) _refresh();
  }

  Widget _ratingCard(WorkerProfile profile) {
    final t = AirwayText.tr;
    final count = profile.ratingCount;
    final score = profile.ratingAvg?.toStringAsFixed(1);
    final bars = profile.ratingBreakdown;
    return Card(clipBehavior: Clip.antiAlias, child: ListTile(
      leading: const Icon(Icons.star_rounded, color: WorkerLook.amber),
      title: Text(profile.hasRatings ? t('$score / 5 · $count ratings', '$score / 5 · $count रेटिंग')
          : t('No ratings yet', 'अभी रेटिंग नहीं मिली है'), style: WorkerLook.heading),
      subtitle: Text(t('Customer feedback', 'ग्राहकों की राय'), style: WorkerLook.small),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () => showModalBottomSheet<void>(
        context: context, showDragHandle: true, useSafeArea: true, isScrollControlled: true,
        builder: (_) => SingleChildScrollView(padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(t('Your customer ratings', 'ग्राहकों से मिली रेटिंग'), style: WorkerLook.page),
            const SizedBox(height: 14),
            if (profile.hasRatings) ...[
              Text(t('$score out of 5 · $count ratings', '5 में से $score · $count रेटिंग'), style: WorkerLook.heading),
              if (bars.length == 5 && bars.fold<int>(0, (a, b) => a + b) == count)
                for (int i = 4; i >= 0; i--)
                  Padding(padding: const EdgeInsets.symmetric(vertical: 7), child: Row(children: [
                    Text('${i + 1} ★', style: WorkerLook.title),
                    const SizedBox(width: 12),
                    Expanded(child: WorkerProgress(bars[i] / count, label: t('${i + 1} stars', '${i + 1} स्टार'))),
                    const SizedBox(width: 12),
                    Text('${bars[i]}', style: WorkerLook.title),
                  ])),
            ] else Text(t('Your first customer rating will appear here.', 'ग्राहक से मिली पहली रेटिंग यहाँ दिखेगी।')),
            const Divider(height: 28),
            Text(t('For a better visit', 'बेहतर सेवा के लिए'), style: WorkerLook.heading),
            const SizedBox(height: 6),
            Text(t('Arrive on time, agree on extra costs before starting and check the finished work with the customer.',
                'समय पर पहुँचें, अतिरिक्त खर्च की पहले मंज़ूरी लें और काम पूरा होने पर ग्राहक को दिखाएँ।'), style: WorkerLook.small),
          ])),
      ),
    ));
  }

  void _showPayouts() {
    _earningTab = 0;
    _changeTab(2);
  }

  Widget _searchField(TextEditingController controller, String hint) => TextField(
    controller: controller, textInputAction: TextInputAction.search,
    style: WorkerLook.title, onChanged: (_) => setState(() {}),
    decoration: InputDecoration(
      prefixIcon: const Icon(Icons.search_rounded, size: 21),
      hintText: hint, hintStyle: WorkerLook.small,
      suffixIcon: controller.text.isEmpty ? null : IconButton(
        tooltip: AirwayText.tr('Clear search', 'खोज हटाएँ'),
        icon: const Icon(Icons.close_rounded, size: 18),
        onPressed: () => setState(controller.clear),
      ),
    ),
  );

  List<String> get _tabTitles => [
    AirwayText.tr('Home', 'होम'), AirwayText.tr('Jobs', 'काम'),
    AirwayText.tr('Earnings', 'कमाई'), AirwayText.tr('Profile', 'प्रोफ़ाइल'),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _jobClock.resume();
    PushNotificationService.initializeForAuthenticatedUser().catchError((_) {});
    _pushOpenSubscription = PushNotificationService.opened.listen(_handlePushOpen);
    _pushForegroundSubscription = PushNotificationService.messages.listen((message) => _handlePushOpen(message, foreground: true));
    _loadDashboard().then((_) async {
      if (!mounted) return;
      _startOfferPolling();
      JobAlerts.listen(_openNativeAlert);
      final id = await JobAlerts.takeOffer();
      if (!mounted) return;
      if (id != null) {
        await _handleOfferAlert(id, foreground: false);
        return;
      }
      final initial = await PushNotificationService.initialMessage().catchError((_) => null);
      if (!mounted) return;
      if (initial != null) {
        await _handlePushOpen(initial);
        return;
      }
      if (_seenOfferAlerts.length > 1000) {
        _seenOfferAlerts.retainAll(_offers.map((offer) => offer.alertKey));
      }
      final recentOffers = _offers.where((offer) =>
          offer.currentStatus == WorkerOffer.pending &&
          !_seenOfferAlerts.contains(offer.alertKey) &&
          (offer.expiresAt == null || offer.expiresAt!.isAfter(DateTime.now())) &&
          DateTime.now().difference(offer.lastAlertAt ?? offer.offeredAt).abs() <= const Duration(minutes: 5)).toList();
      _seenOfferAlerts.addAll(_offers.where((offer) => !recentOffers.contains(offer)).map((offer) => offer.alertKey));
      if (recentOffers.isNotEmpty && !_incomingOfferDialogOpen && ModalRoute.of(context)?.isCurrent == true) {
        _seenOfferAlerts.add(recentOffers.first.alertKey);
        _showIncomingOffer(recentOffers.first);
      }
    });
  }

  @override
  void dispose() {
    JobAlerts.listen(null);
    _jobClock.dispose();
    _jobSearch.dispose();
    _earningSearch.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _offerPollTimer?.cancel();
    _expiryTimer?.cancel();
    _pushOpenSubscription?.cancel();
    _pushForegroundSubscription?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _jobClock.pause();
      return;
    }
    _jobClock.resume();
    PushNotificationService.initializeForAuthenticatedUser().catchError((_) {});
    if (_openingJobAlert) return;
    if (_selectedTab == 2) {
      _refresh();
    } else {
      _pollNewOffers();
    }
  }

  Future<void> _handlePushOpen(RemoteMessage message, {bool foreground = false}) async {
    if (!mounted) return;
    if (message.data['notification_kind'] == 'worker_visit_cancelled') {
      await _refresh();
      return;
    }
    if (message.data['notification_kind'] == 'cash_review') {
      final id = int.tryParse(message.data['assignment_id']?.toString() ?? '');
      if (id == null) return;
      if (ModalRoute.of(context)?.isCurrent == true) {
        if (foreground) {
          await _refresh();
        } else {
          _openAssignedJobs(assignmentId: id);
        }
      }
      return;
    }
    if (message.data['notification_kind'] != 'worker_offer') return;
    final offerId = int.tryParse(message.data['offer_id']?.toString() ?? '');
    if (offerId != null) await _handleOfferAlert(offerId, foreground: foreground);
  }

  bool _openingJobAlert = false;

  Future<void> _openNativeAlert() async {
    final id = await JobAlerts.takeOffer();
    if (id != null && mounted) await _handleOfferAlert(id, foreground: false);
  }

  Future<void> _handleOfferAlert(int offerId, {required bool foreground}) async {
    if (!foreground) _openingJobAlert = true;
    final version = ++_offerVersion;
    try {
      final latest = await WorkerApi.getJobOffers(focusOfferId: offerId);
      if (!mounted || version != _offerVersion) return;
      setState(() {
        _offersError = null;
        _replaceOffers(latest);
      });
      final matching = latest.where((item) =>
          item.id == offerId && item.currentStatus == WorkerOffer.pending).toList();
      if (matching.isNotEmpty) {
        if (foreground && (_seenOfferAlerts.contains(matching.first.alertKey) ||
            ModalRoute.of(context)?.isCurrent != true)) return;
        if (!_incomingOfferDialogOpen) {
          _seenOfferAlerts.add(matching.first.alertKey);
          await _showIncomingOffer(matching.first);
        }
      } else if (!foreground) {
        _openOffers(focusOfferId: offerId);
      }
    } catch (_) {
      if (mounted && !foreground) _openOffers(focusOfferId: offerId);
    } finally {
      if (!foreground) _openingJobAlert = false;
    }
  }

  void _startOfferPolling() {
    _offerPollTimer?.cancel();
    _offerPollTimer = Timer.periodic(const Duration(seconds: 15), (_) => _pollNewOffers());
  }

  Future<void> _pollNewOffers() async {
    if (!mounted || _loading || _openingJobAlert || _offerActionsInProgress.isNotEmpty ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
    final version = ++_offerVersion;
    try {
      final latest = await WorkerApi.getJobOffers();
      if (!mounted || version != _offerVersion) return;
      final closed = _offers.any((o) => o.status == WorkerOffer.accepted &&
          !latest.any((fresh) => fresh.id == o.id && fresh.status == WorkerOffer.accepted &&
              fresh.orderServices.length == o.orderServices.length));
      if (closed) {
        await _refresh();
        return;
      }
      final incoming = latest.where((offer) =>
          offer.currentStatus == WorkerOffer.pending && !_seenOfferAlerts.contains(offer.alertKey)).toList();
      _seenOfferAlerts.addAll(
        latest.where((offer) => offer.currentStatus != WorkerOffer.pending).map((offer) => offer.alertKey),
      );
      setState(() {
        _replaceOffers(latest);
        _offersError = null;
      });
      if (incoming.isNotEmpty && !_incomingOfferDialogOpen && ModalRoute.of(context)?.isCurrent == true) {
        _seenOfferAlerts.add(incoming.first.alertKey);
        _showIncomingOffer(incoming.first);
      }
    } catch (_) {
      // Keep the dashboard usable if a background refresh temporarily fails.
    }
  }

  Future<void> _showIncomingOffer(WorkerOffer offer) async {
    if (!mounted || _incomingOfferDialogOpen) return;
    _incomingOfferDialogOpen = true;
    var now = DateTime.now();
    var responding = false;
    String? responseError;
    final openedAt = DateTime.now();
    Timer? countdownTimer;
    Map<String, String>? photoHeaders;

    if (offer.customerIssuePhotoUrl?.isNotEmpty == true ||
        offer.formResponses.any((item) => (item['photo_url']?.toString() ?? '').isNotEmpty)) {
      try {
        photoHeaders = await WorkerApi.getAuthHeaders();
      } catch (_) {
        // Text and offer actions remain available if photo auth is temporarily unavailable.
      }
    }

    void ring() {
      final expiry = (offer.expiresAt ?? offer.scheduledAt)?.toLocal();
      if (mounted && !responding && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
          (expiry == null || expiry.isAfter(DateTime.now()))) {
        unawaited(SystemSound.play(SystemSoundType.alert));
        unawaited(HapticFeedback.vibrate());
      }
    }

    final t = AirwayText.tr;
    String countdownLabel() {
      final expiry = (offer.expiresAt ?? offer.scheduledAt)?.toLocal();
      if (expiry == null) return t('New request', 'नई रिक्वेस्ट');
      final seconds = (expiry.difference(now).inMilliseconds / 1000).ceil();
      if (seconds <= 0) return t('Expired', 'समय समाप्त');
      final days = seconds ~/ 86400;
      final hours = (seconds % 86400) ~/ 3600;
      if (days > 0) return t('$days d $hours h left', '$days दिन $hours घंटे बाकी');
      final clock = [hours, (seconds % 3600) ~/ 60, seconds % 60]
          .map((part) => part.toString().padLeft(2, '0')).join(':');
      return t('$clock left', '$clock बाकी');
    }

    if (!mounted || offer.currentStatus != WorkerOffer.pending) {
      _incomingOfferDialogOpen = false;
      return;
    }
    ring();
    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            countdownTimer ??= Timer.periodic(const Duration(seconds: 1), (_) {
              if (!dialogContext.mounted || ModalRoute.of(dialogContext)?.isCurrent != true) return;
              setDialogState(() => now = DateTime.now());
              final stillOpen = _offers.any((current) =>
                  current.alertKey == offer.alertKey && current.currentStatus == WorkerOffer.pending);
              if (!responding && (!stillOpen ||
                  (responseError == null && now.difference(openedAt) >= const Duration(seconds: 30)))) {
                Navigator.of(dialogContext).pop();
              }
            });

            final expiry = (offer.expiresAt ?? offer.scheduledAt)?.toLocal();
            final expired = expiry != null && !expiry.isAfter(now);

            Future<void> respond(bool accept) async {
                if (responding || expired || offer.currentStatus != WorkerOffer.pending ||
                    (accept ? !offer.canAccept || offer.workerPayout == null : !offer.canDecline)) return;
              setDialogState(() {
                responding = true;
                responseError = null;
              });
              try {
                int? assignmentId;
                if (accept) {
                  assignmentId = await WorkerApi.acceptOffer(offer.id);
                } else {
                  await WorkerApi.declineOffer(offer.id);
                }
                if (dialogContext.mounted) Navigator.of(dialogContext).pop();
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                    content: Text(accept
                        ? AirwayText.tr('Request accepted. Assignment confirmed.', 'रिक्वेस्ट स्वीकार हो गई। असाइनमेंट कन्फ़र्म है।')
                        : AirwayText.tr('Request declined.', 'रिक्वेस्ट अस्वीकार कर दी गई।')),
                  ));
                  await _afterOffer(assignmentId);
                }
              } catch (error) {
                if (mounted) await _refresh();
                final latestMatches = _offers.where((item) => item.id == offer.id).toList();
                if (latestMatches.isNotEmpty && latestMatches.first.currentStatus != WorkerOffer.pending) {
                  if (dialogContext.mounted) Navigator.of(dialogContext).pop();
                  return;
                }
                if (dialogContext.mounted) {
                  setDialogState(() {
                    responseError = error.toString().replaceFirst('Exception: ', '');
                    responding = false;
                  });
                }
              }
            }

            return PopScope(
              canPop: !responding,
              child: AlertDialog(
                backgroundColor: Colors.white,
                surfaceTintColor: Colors.transparent,
                shape: WorkerLook.outline,
                insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
                titlePadding: const EdgeInsets.fromLTRB(18, 10, 8, 0),
                contentPadding: const EdgeInsets.fromLTRB(18, 8, 18, 10),
                actionsPadding: const EdgeInsets.fromLTRB(12, 4, 16, 14),
                title: Row(children: [
                  Expanded(child: Text(offer.alertCount > 1
                      ? t('Request reminder', 'रिक्वेस्ट फिर से देखें')
                      : t('New service request', 'नई सेवा रिक्वेस्ट'), style: WorkerLook.heading)),
                  IconButton(
                    tooltip: t('Review later', 'बाद में देखें'),
                    onPressed: responding ? null : () => Navigator.of(dialogContext).pop(),
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
                ]),
                content: SizedBox(
                  width: 420,
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        WorkerServiceHeading(
                          title: offer.serviceTitle ?? 'AIRway', image: offer.serviceImageUrl,
                          reference: '${t('Booking', 'बुकिंग')} #${offer.bookingId}', variant: offer.variantTitle,
                        ),
                        const SizedBox(height: 10),
                        OfferHighlights(offer, animate: true),
                        if (offer.scheduledAt != null)
                          WorkerInfo(Icons.calendar_month_outlined, _dateLabel(offer.scheduledAt)),
                        WorkerInfo(Icons.timer_outlined, t('${offer.expectedDurationMinutes} min estimated',
                            'लगभग ${offer.expectedDurationMinutes} मिनट')),
                        WorkerTag(countdownLabel(), icon: Icons.timer_outlined, color: WorkerLook.amber),
                        if (offer.orderServices.length > 1) ...[
                          const SizedBox(height: 10),
                          Text(AirwayText.tr('Services in this order', 'इस ऑर्डर की सेवाएँ'), style: const TextStyle(fontWeight: FontWeight.w700)),
                          for (final item in offer.orderServices)
                            Padding(
                              padding: const EdgeInsets.only(top: 5),
                              child: Text(
                                '• ${item['service_title'] ?? 'Service'}'
                                '${item['variant_title'] == null ? '' : ' — ${item['variant_title']}'}'
                                '${item['quantity'] == null ? '' : ' × ${item['quantity']}'}'
                                '${item['scheduled_at'] == null ? '' : ' · ${_dateLabel(item['scheduled_at'])}'}',
                              ),
                            ),
                        ],
                        if (offer.serviceAddress?.isNotEmpty == true) ...[
                          WorkerInfo(Icons.location_on_outlined, offer.serviceAddress!),
                          TextButton.icon(
                            onPressed: () => _openOfferMap(offer),
                            icon: const Icon(Icons.directions_rounded, size: 17),
                            label: Text(AirwayText.tr('Open customer location', 'ग्राहक की लोकेशन खोलें')),
                          ),
                        ],
                        if (offer.quantity > 1)
                          WorkerInfo(Icons.format_list_numbered_rounded, '${t('Quantity', 'मात्रा')} · ${offer.quantity}'),
                        if (offer.serviceMaterialRequirements.isNotEmpty)
                          WorkerInfo(Icons.home_repair_service_outlined, offer.serviceMaterialRequirements.join(', ')),
                        if (offer.customerAnswers.isNotEmpty ||
                            offer.formResponses.isNotEmpty || offer.customerIssuePhotoUrl?.isNotEmpty == true ||
                            offer.serviceDescription?.isNotEmpty == true || offer.bookingNotes?.isNotEmpty == true ||
                            offer.addons.isNotEmpty || (offer.customerReputation['customer_rating_comments'] as List? ?? []).isNotEmpty)
                          ExpansionTile(
                            key: const PageStorageKey('offer-summary'),
                            title: Text(t('Customer & job details', 'ग्राहक और काम की जानकारी'), style: WorkerLook.title),
                            tilePadding: EdgeInsets.zero,
                            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                                ...((offer.customerReputation['customer_rating_comments'] as List? ?? []).take(2).map((comment) => Text('“${comment.toString()}”', style: const TextStyle(fontSize: 12, fontStyle: FontStyle.italic)))),
                              if (offer.serviceDescription?.trim().isNotEmpty == true)
                                Padding(padding: const EdgeInsets.only(top: 8), child: Text(offer.serviceDescription!, style: const TextStyle(fontSize: 12, height: 1.4))),
                              if (offer.customerIssuePhotoUrl?.isNotEmpty == true) ...[
                                const SizedBox(height: 8),
                                Text(AirwayText.tr('Customer reference photo', 'ग्राहक की भेजी फोटो'), style: const TextStyle(fontWeight: FontWeight.w700)),
                                if (photoHeaders != null)
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(10),
                                    child: Image.network(offer.customerIssuePhotoUrl!, headers: photoHeaders, height: 130, width: double.infinity, fit: BoxFit.cover,
                                      errorBuilder: (_, __, ___) => const SizedBox.shrink()),
                                  ),
                              ],
                              if (offer.bookingNotes?.trim().isNotEmpty == true)
                                Padding(padding: const EdgeInsets.only(top: 6), child: Text(AirwayText.tr('Customer message: ${offer.bookingNotes}', 'ग्राहक का संदेश: ${offer.bookingNotes}'), style: const TextStyle(fontSize: 12, height: 1.35))),
                              for (final entry in offer.customerAnswers.entries)
                                Text(workerCustomerAnswerLabel(entry.key, entry.value)),
                              for (final answer in offer.formResponses) ...[
                                Text('${answer['label'] ?? answer['key']}: ${answer['value']}'),
                                if ((answer['photo_url']?.toString() ?? '').isNotEmpty && photoHeaders != null)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 5),
                                    child: Image.network(answer['photo_url'].toString(), headers: photoHeaders, height: 110, fit: BoxFit.cover,
                                      errorBuilder: (_, __, ___) => const SizedBox.shrink()),
                                  ),
                              ],
                              if (offer.addons.isNotEmpty)
                                Text(AirwayText.tr('Add-ons: ${offer.addons.map((item) => item['title']).join(', ')}', 'अतिरिक्त सेवाएँ: ${offer.addons.map((item) => item['title']).join(', ')}')),
                            ],
                          ),
                        if (responseError != null)
                          Padding(padding: const EdgeInsets.only(top: 8), child: Text(responseError!, style: const TextStyle(color: Colors.red, fontSize: 12))),
                        const SizedBox(height: 8),
                        Text(t('Close to review later. Declining has no penalty.',
                            'बाद में देखने के लिए बंद करें। मना करने पर कोई पेनल्टी नहीं है।'),
                          style: WorkerLook.small),
                      ],
                    ),
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: responding || expired || !offer.canDecline ? null : () => respond(false),
                    child: Text(t('Decline', 'मना करें')),
                  ),
                  if (offer.requiresOnline)
                    FilledButton(
                      onPressed: responding || expired ? null : () async {
                        setDialogState(() => responding = true);
                        await _toggleAvailability(true);
                        if (!dialogContext.mounted) return;
                        final matches = _offers.where((item) => item.id == offer.id);
                        if (matches.isEmpty || matches.first.currentStatus != WorkerOffer.pending) {
                          Navigator.pop(dialogContext);
                          return;
                        }
                        setDialogState(() {
                          offer = matches.first;
                          responding = false;
                          if (offer.requiresOnline) {
                            responseError = t('Could not go online. Please try again.',
                                'ऑनलाइन नहीं हो सके। फिर कोशिश करें।');
                          }
                        });
                      },
                      child: Text(t('Go online to accept', 'स्वीकारने के लिए ऑनलाइन हों')),
                    )
                  else
                    FilledButton(
                    onPressed: responding || expired || !offer.canAccept || offer.workerPayout == null
                        ? null : () => respond(true),
                    child: responding
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : Text(offer.workerPayout == null
                            ? AirwayText.tr('Payout not set', 'कमाई अभी उपलब्ध नहीं है')
                          : t('Accept', 'स्वीकार करें')),
                  ),
                ],
              ),
            );
          },
        ),
      );
    } finally {
      countdownTimer?.cancel();
      _incomingOfferDialogOpen = false;
    }
  }

  Future<T?> _loadSection<T>(
    Future<T> Function() load,
    void Function(String message) onError,
  ) async {
    try {
      return await load();
    } catch (error) {
      onError(error.toString().replaceFirst('Exception: ', ''));
      return null;
    }
  }

  Future<void> _loadDashboard({bool showLoader = true}) async {
    final version = ++_dashboardVersion;
    final payoutAccountRevision = _payoutAccountRevision;
    final offerVersion = ++_offerVersion;
    if (mounted && (showLoader || _error != null)) {
      setState(() {
        _loading = true;
        _error = null;
        _offersError = null;
        _jobsError = null;
        _earningsError = null;
        _missionWalletError = null;
      });
    }

    String? profileError;
    String? offersError;
    String? jobsError;
    String? earningsError;
    String? missionWalletError;

    final profileFuture = _loadSection(
      WorkerApi.getMyProfile,
      (message) => profileError = message,
    );
    final offersFuture = _loadSection(
      WorkerApi.getJobOffers,
      (message) => offersError = message,
    );
    final jobsFuture = _loadSection(
      () => WorkerApi.getAssignedJobs(history: true),
      (message) => jobsError = message,
    );
    final earningsFuture = _loadSection(
      WorkerApi.getEarnings,
      (message) => earningsError = message,
    );
    final missionWalletFuture = _loadSection(
      WorkerApi.getMissionWallet,
      (message) => missionWalletError = message,
    );

    try {
      final profile = await profileFuture;
      if (profile == null) {
        throw Exception(profileError ?? 'Could not load your worker profile.');
      }
      if (profile.status != 'approved') {
        throw Exception('Your worker profile is ${profile.status}. Contact AIRway support.');
      }

      final results = await Future.wait<dynamic>([
        offersFuture,
        jobsFuture,
        earningsFuture,
        missionWalletFuture,
      ]);
      if (!mounted || version != _dashboardVersion) return;

      setState(() {
        // A refresh started before a bank change must not restore the previous account.
        if (payoutAccountRevision == _payoutAccountRevision) _profile = profile;
        if (offerVersion == _offerVersion) {
          _offersError = offersError;
          if (results[0] != null) _replaceOffers(results[0] as List<WorkerOffer>);
        }
        if (results[1] != null) {
          _assignedJobs = results[1] as List<Map<String, dynamic>>;
        }
        if (results[2] != null) {
          final earningsPage = results[2] as Map<String, dynamic>;
          _earnings = (earningsPage['results'] as List? ?? const [])
              .whereType<Map>()
              .map((item) => Map<String, dynamic>.from(item))
              .toList();
          _earningsSummary = earningsPage['summary'] is Map
              ? Map<String, dynamic>.from(earningsPage['summary'] as Map)
              : {};
          _withdrawalSummary = earningsPage['withdrawal'] is Map
              ? Map<String, dynamic>.from(earningsPage['withdrawal'] as Map)
              : {};
          _earningsNextOffset = int.tryParse(
            '${earningsPage['next_offset'] ?? ''}',
          );
        }
        if (results[3] != null) {
          _missionWallet = results[3] as Map<String, dynamic>;
        }
        _jobsError = jobsError;
        _earningsError = earningsError;
        _missionWalletError = missionWalletError;
      });
    } catch (error) {
      if (mounted && version == _dashboardVersion) {
        setState(() {
          _error = error.toString().replaceFirst('Exception: ', '');
        });
      }
    } finally {
      if (mounted && version == _dashboardVersion && _loading) setState(() => _loading = false);
    }
  }

  Future<void> _refresh() => _loadDashboard(showLoader: false);

  Future<void> _toggleAvailability(bool value) async {
    if (_availabilitySaving) return;
    setState(() => _availabilitySaving = true);
    try {
      final actual = await WorkerApi.updateOnlineStatus(value);
      if (mounted && _profile != null) {
        setState(() {
          _profile = WorkerProfile(
            id: _profile!.id,
            status: _profile!.status,
            name: _profile!.name,
            phone: _profile!.phone,
            bank: _profile!.bank,
            isOnline: actual,
            hasBasePin: _profile!.hasBasePin,
            ratingAvg: _profile!.ratingAvg,
            ratingCount: _profile!.ratingCount,
            ratingBreakdown: _profile!.ratingBreakdown,
            performance: _profile!.performance,
            experienceYears: _profile!.experienceYears,
            rejectionReason: _profile!.rejectionReason,
            qualification: _profile!.qualification,
            equipmentDetails: _profile!.equipmentDetails,
            residentialAddress: _profile!.residentialAddress,
            landmark: _profile!.landmark,
            bio: _profile!.bio,
            photoUrl: _profile!.photoUrl,
            serviceItems: _profile!.serviceItems,
            services: _profile!.services,
            zones: _profile!.zones,
            schedules: _profile!.schedules,
            documents: _profile!.documents,
          );
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(actual ? 'You are now online' : 'You are now offline')),
        );
        await _refresh();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AirwayText.tr('Could not update availability: $e', 'उपलब्धता अपडेट नहीं हो सकी: $e'))),
        );
      }
    } finally {
      if (mounted) setState(() => _availabilitySaving = false);
    }
  }

  Future<void> _editProfile() async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => WorkerProfileEditScreen(profile: _profile!)),
    );
    // Profile fields, photos and individual services are saved independently.
    if (mounted) await _refresh();
  }

  Future<void> _editAccountProfile() async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const AccountProfileScreen(workerMode: true)),
    );
    if (changed == true) await _refresh();
  }

  Future<void> _openNotificationPreferences() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => const NotificationPreferencesScreen(workerMode: true)),
    );
  }

  Future<void> _manageServices() async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => WorkerServiceManagementScreen(profile: _profile!)),
    );
    // Profile fields, photos and individual services are saved independently.
    if (mounted) await _refresh();
  }

  String? _photoUrl(WorkerProfile profile) {
    final raw = profile.photoUrl;
    if (raw == null || raw.trim().isEmpty) return null;
    return Uri.parse(AuthApi.baseUrl).resolve(raw).toString();
  }

  Future<void> _switchToCustomerMode() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: Text(AirwayText.tr('Switch to Customer?', 'कस्टमर मोड पर जाएँ?')),
        content: Text(AirwayText.tr('You will return to Customer Home using this same account. Your worker profile and job history will remain saved.', 'आप इसी खाते से कस्टमर होम पर लौटेंगे। आपकी वर्कर प्रोफ़ाइल और जॉब हिस्ट्री सुरक्षित रहेगी।')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: Text(AirwayText.tr('Cancel', 'रद्द करें'))),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: Text(AirwayText.tr('Switch', 'बदलें'))),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await WorkerAppApi.switchToCustomerMode();
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(MaterialPageRoute(builder: (_) => const CustomerHomeScreen()), (_) => false);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AirwayText.tr('Could not switch to Customer mode: $e', 'कस्टमर मोड पर नहीं जा सके: $e'))));
    }
  }

  Future<void> _endSession({required bool switchAccount}) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: Text(switchAccount ? 'Switch account?' : 'Log out?'),
        content: Text(switchAccount ? 'You will be signed out so another AIRway account can sign in on this device.' : 'You will be securely signed out of AIRway.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: Text(AirwayText.tr('Cancel', 'रद्द करें'))),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: Text(switchAccount ? 'Continue' : 'Log out')),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await PushNotificationService.unregisterCurrentDevice();
    } catch (_) {
      // Session cleanup must still complete if the push service is unavailable.
    }
    await SecureSessionStorage.clearSession();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(MaterialPageRoute(builder: (_) => const WelcomeScreen()), (_) => false);
  }
  Future<void> _openOffers({int? focusOfferId}) async {
    final assignmentId = await Navigator.of(context).push<int>(
      MaterialPageRoute(builder: (_) => JobOffersScreen(focusOfferId: focusOfferId)),
    );
    if (mounted) await _afterOffer(assignmentId);
  }

  Future<void> _afterOffer(int? assignmentId) async {
    await _refresh();
    if (mounted && assignmentId != null) {
      _openAssignedJobs(assignmentId: assignmentId);
    }
  }

  void _showJobs({bool today = false}) {
    if (!mounted) return;
    _jobSearch.clear();
    _jobFilter = today ? 1 : 0;
    _changeTab(1);
  }

  void _openAssignedJobs({required int assignmentId}) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => AssignedJobScreen(assignmentId: assignmentId),
      ),
    ).then((_) {
      if (mounted) _refresh();
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const WorkerPage(body: AirSkeleton());
    }

    if (_error != null) {
      return WorkerPage(
        appBar: AppBar(title: Text(AirwayText.tr('Worker Dashboard', 'वर्कर डैशबोर्ड'))),
        body: WorkerRetry(title: _error!, onRetry: _loadDashboard),
      );
    }

    final profile = _profile!;
    final photo = _photoUrl(profile);
    final name = profile.name?.trim() ?? '';
    final tabs = _tabTitles;
    return WorkerPage(
      appBar: AppBar(
        toolbarHeight: MediaQuery.textScalerOf(context).scale(14) > 18 ? 74 : 58,
        title: _selectedTab == 0
            ? Row(children: [
                InkWell(
                  borderRadius: BorderRadius.circular(22),
                  onTap: () => _changeTab(3),
                  child: Semantics(
                    label: tabs[3], button: true,
                    child: CircleAvatar(
                      radius: 19, backgroundColor: WorkerLook.soft,
                      foregroundImage: photo == null ? null : NetworkImage(photo),
                      onForegroundImageError: photo == null ? null : (_, __) {},
                      child: const Icon(Icons.person_outline_rounded, color: WorkerLook.green, size: 21),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(AirwayText.tr('Hello', 'नमस्ते'), style: WorkerLook.small),
                  Text(name.isEmpty ? AirwayText.tr('Partner', 'पार्टनर') : name,
                      overflow: TextOverflow.ellipsis, style: WorkerLook.heading),
                ])),
              ])
            : Text(tabs[_selectedTab]),
        actions: [
          NotificationBellButton(workerMode: true, onVisit: _afterOffer),
          IconButton(
            tooltip: AirwayText.tr('Refresh', 'रीफ़्रेश करें'),
            onPressed: _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        // Keep exactly one scrollable tab mounted at a time. Keeping several
        // ListViews alive inside an IndexedStack can trigger competing sliver
        // layout passes on some Android devices.
        child: _buildSelectedTab(profile),
      ),
      bottomNavigationBar: NavigationBar(
          animationDuration: AirMotion.time(context, 235),
        selectedIndex: _selectedTab,
        labelBehavior: WorkerLook.narrow(context, MediaQuery.sizeOf(context).width)
            ? NavigationDestinationLabelBehavior.onlyShowSelected
            : NavigationDestinationLabelBehavior.alwaysShow,
        onDestinationSelected: (index) {
            if (index != _selectedTab) AirMotion.selection(context);
            _changeTab(index);
          },
        destinations: [
          NavigationDestination(icon: const Icon(Icons.home_outlined), selectedIcon: const Icon(Icons.home_rounded), label: tabs[0]),
          NavigationDestination(
            icon: Badge(isLabelVisible: _waiting.isNotEmpty && _offersError == null,
                backgroundColor: WorkerLook.green, child: const Icon(Icons.work_outline_rounded)),
            selectedIcon: const Icon(Icons.work_rounded), label: tabs[1],
          ),
          NavigationDestination(icon: const Icon(Icons.account_balance_wallet_outlined), selectedIcon: const Icon(Icons.account_balance_wallet_rounded), label: tabs[2]),
          NavigationDestination(icon: const Icon(Icons.person_outline_rounded), selectedIcon: const Icon(Icons.person_rounded), label: tabs[3]),
        ],
      ),
    );
  }

  Widget _buildSelectedTab(WorkerProfile profile) {
    return switch (_selectedTab) {
      0 => _buildHomeTab(profile),
      1 => _buildJobsTab(),
      2 => _buildEarningsTab(),
      _ => _buildProfileTab(profile),
    };
  }

  Widget _page(List<Widget> children) => ListView(
        key: PageStorageKey<String>('worker-$_selectedTab-${_selectedTab == 2 ? _earningTab : 0}-'
            '${_selectedTab == 2 && _earningTab == 1 ? _historyStatus ?? 'all' : ''}'),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: children,
      );

  List<WorkerOffer> get _waiting {
    final offers = _offers.where((o) => o.currentStatus == WorkerOffer.pending).toList();
    int deadline(WorkerOffer o) => (o.expiresAt ?? o.scheduledAt)?.millisecondsSinceEpoch ?? 8640000000000000;
    return offers..sort((a, b) => deadline(a).compareTo(deadline(b)));
  }

  Widget _buildHomeTab(WorkerProfile profile) {
    final t = AirwayText.tr;
    final pending = _waiting;
    final now = DateTime.now();
    final jobs = activeJobs(_assignedJobs, now);
    final week = List.generate(7, (i) => DateUtils.addDaysToDate(DateUtils.dateOnly(now), i));
    final selectedDay = week.where((day) => DateUtils.isSameDay(day, _focusDay)).firstOrNull ?? week.first;
    final todayCount = jobs.where((job) => DateUtils.isSameDay(jobStart(job), now)).length;
    final working = jobs.where(isWorking).toList();
    final upcoming = jobs.where(awaitingVisit).toList();
    final other = jobs.where((job) => !isWorking(job) && !awaitingVisit(job));
    final selected = jobs.where((job) => DateUtils.isSameDay(jobStart(job), selectedDay));
    return _page([
      _overview(profile, pending.length, todayCount),
      if (_jobsError != null)
        _SectionErrorCard(message: _jobsError!, onRetry: _refresh)
      else if (working.isNotEmpty) ...[
        _sectionHeading(t('Current work', 'अभी का काम')),
        ...working.map(_buildJobPreview),
      ],
      if (_offersError != null)
        _SectionErrorCard(message: _offersError!, onRetry: _refresh)
      else if (pending.isNotEmpty) ...[
        _sectionHeading(t('New requests', 'नई रिक्वेस्ट'), action: t('See all', 'सभी देखें'), onAction: _openOffers),
        ...pending.take(2).map(_buildOfferPreview),
      ],
      if (_jobsError == null && upcoming.isNotEmpty) ...[
        _sectionHeading(t('Accepted jobs · ${upcoming.length}', 'स्वीकृत काम · ${upcoming.length}'),
            action: t('All jobs', 'सभी काम'), onAction: _showJobs),
        ...upcoming.map(_buildJobPreview),
      ],
      if (_jobsError == null) ...[
        _sectionHeading(t('Your week', 'आपका सप्ताह'), action: t('Working hours', 'कार्य समय'), onAction: () async {
          await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const WorkerAvailabilitySettingsScreen()));
          if (mounted) await _refresh();
        }),
        WorkerAgenda(
          week: week, selected: selectedDay,
          starts: jobs.map(jobStart).whereType<DateTime>().toList(),
          schedules: profile.schedules,
          onDay: (day) => setState(() => _focusDay = day),
        ),
        if (selected.isEmpty)
          Padding(padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
            child: Text(t('No visits scheduled for this day.', 'इस दिन कोई काम तय नहीं है।'), style: WorkerLook.small))
        else if (_focusDay != null)
          for (final job in selected)
            ListTile(
              dense: true,
              title: Text(job['service_title']?.toString() ?? t('Service job', 'सर्विस')),
              subtitle: Text(_dateLabel(job['scheduled_at'])),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: job['id'] is int ? () => _openAssignedJobs(assignmentId: job['id'] as int) : null,
            ),
        if (other.isNotEmpty) ...[
          _sectionHeading(t('Still open', 'अधूरे काम'), action: t('View all', 'सभी देखें'), onAction: _showJobs),
          ...other.map(_buildJobPreview),
        ],
      ],
      if (_missionWallet != null && _missionWalletError == null)
        Padding(padding: const EdgeInsets.only(top: 10), child: AirLift(child: WorkerGoals(_missionWallet!, onOpen: () {
          _earningTab = 2;
          _changeTab(2);
        }))),
      if (_earningsError == null && _payout.canRequest)
        Card(child: ListTile(onTap: _showPayouts,
          leading: const WorkerIcon(Icons.account_balance_outlined),
          title: Text(t('${_payout.balance} ready for payout', '${_payout.balance} निकासी के लिए उपलब्ध'), style: WorkerLook.title),
          trailing: const Icon(Icons.chevron_right_rounded))),
      _ratingCard(profile),
    ]);
  }

  Widget _buildJobsTab() {
    final t = AirwayText.tr;
    final now = DateTime.now();
    final query = _jobSearch.text.trim().toLowerCase();
    final pending = _waiting;
    final active = activeJobs(_assignedJobs, now);
    final history = _assignedJobs.where(isClosedJob).toList()
      ..sort((a, b) => (jobStart(b)?.millisecondsSinceEpoch ?? 0)
          .compareTo(jobStart(a)?.millisecondsSinceEpoch ?? 0));
    bool matches(Map<String, dynamic> job) => query.isEmpty ||
        [job['service_title'], '#${job['booking_id'] ?? job['id']}']
            .join(' ').toLowerCase().contains(query);
    final groups = [
      active.where(matches).toList(),
      active.where((job) => DateUtils.isSameDay(jobStart(job), now) && matches(job)).toList(),
      history.where(matches).toList(),
    ];
    final results = groups[_jobFilter];
    final labels = [t('Active', 'चालू'), t('Today', 'आज'), t('History', 'इतिहास')];
    return _page([
      Card(child: ListTile(
        leading: const WorkerIcon(Icons.inbox_outlined),
        title: Text(t('Service requests', 'सर्विस रिक्वेस्ट')),
        subtitle: Text(_offersError != null ? t('Open to refresh', 'अपडेट के लिए खोलें')
            : pending.isEmpty ? t('No pending requests', 'कोई नई रिक्वेस्ट नहीं')
            : t('${pending.length} awaiting a reply', '${pending.length} जवाब बाकी हैं')),
        trailing: const Icon(Icons.chevron_right_rounded), onTap: _openOffers,
      )),
      if (_jobsError != null)
        _SectionErrorCard(message: _jobsError!, onRetry: _refresh)
      else ...[
        const SizedBox(height: 4),
        _searchField(_jobSearch, t('Search service or booking ID', 'सेवा या बुकिंग आईडी खोजें')),
        const SizedBox(height: 8),
        WorkerFilters(
          selected: _jobFilter, onChange: (index) => setState(() => _jobFilter = index),
          labels: [for (var i = 0; i < labels.length; i++) '${labels[i]}  ${groups[i].length}'],
        ),
        const SizedBox(height: 10),
        if (results.isEmpty) ...[
          _EmptyCard(
            icon: query.isEmpty ? Icons.work_outline_rounded : Icons.search_off_rounded,
            title: query.isNotEmpty ? t('No matching jobs', 'ऐसा कोई काम नहीं मिला')
                : _jobFilter == 2 ? t('No past jobs', 'कोई पुराना काम नहीं')
                : _jobFilter == 1 ? t('No open jobs today', 'आज कोई खुला काम नहीं')
                : t('No active jobs', 'कोई चालू काम नहीं'),
            subtitle: query.isNotEmpty ? t('Try another name or ID.', 'दूसरा नाम या आईडी आज़माएँ।')
                : _jobFilter == 2 ? t('Closed jobs will appear here.', 'बंद काम यहाँ दिखेंगे।')
                : t('Accepted jobs will appear here.', 'स्वीकार किए गए काम यहाँ दिखेंगे।'),
          ),
          if (query.isNotEmpty || _jobFilter != 0)
            TextButton(onPressed: _showJobs, child: Text(t('Show active jobs', 'चालू काम देखें'))),
        ] else ...results.map(_buildJobPreview),
      ],
    ]);
  }

  Future<void> _loadMoreEarnings() async {
    if (_earningsHistoryLoadingMore || _earningsNextOffset == null) return;
    final current = _earnings;
    setState(() => _earningsHistoryLoadingMore = true);
    try {
      final page = await WorkerApi.getEarnings(offset: _earningsNextOffset!);
      if (!mounted || !identical(current, _earnings)) return;
      final nextRows = (page['results'] as List? ?? const [])
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList();
      setState(() {
        _earnings = [..._earnings, ...nextRows];
        _earningsNextOffset = int.tryParse('${page['next_offset'] ?? ''}');
      });
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AirwayText.tr('Could not load older earnings: $error', 'पुरानी कमाई लोड नहीं हुई: $error'))),
        );
      }
    } finally {
      if (mounted) setState(() => _earningsHistoryLoadingMore = false);
    }
  }

  WorkerPayoutAccount _payoutAccount() => WorkerPayoutAccount(
    bank: _profile?.bank,
    enabled: !_earningsWithdrawalSubmitting && !_missionWithdrawalSaving,
    onApply: _savePayoutAccount,
  );

  Future<void> _savePayoutAccount(WorkerBank preview) async {
    final updated = await WorkerApi.updateMyProfile({'bank_verification': preview.verification!});
    if (updated.bank?.version == null || updated.bank?.last4 != preview.last4) {
      throw const BankRequestError(409);
    }
    if (!mounted) return;
    setState(() {
      _payoutAccountRevision++;
      _profile = updated;
    });
    final t = AirwayText.tr;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(t('Bank saved for future payouts.', 'आगे के भुगतान के लिए बैंक सेव हो गया।')),
    ));
    unawaited(_refresh());
  }

  JobPayout get _payout => JobPayout(_earningsSummary, _withdrawalSummary);

  Future<void> _requestEarningsWithdrawal() async {
    final payout = _payout;
    if (_earningsWithdrawalSubmitting || !payout.canRequest || _earningsError != null) return;
    final bank = _profile?.bank;
    if (bank == null || bank.version == null) return;
    final selected = await reviewBankPayout(context, bank, payout.available!, minimumBalance: payout.minimum);
    if (selected == null || !mounted || _earningsWithdrawalSubmitting) return;
    final t = AirwayText.tr;
    final current = _payout;
    if (_earningsError != null || !current.canRequest || current.available != payout.available ||
        current.latest?['id'] != payout.latest?['id'] || bank.version != _profile?.bank?.version) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(t('Payout details changed. Review them before requesting again.',
            'भुगतान की जानकारी बदली है। अनुरोध से पहले उसे फिर जाँचें।')),
      ));
      return;
    }
    setState(() => _earningsWithdrawalSubmitting = true);
    try {
      final result = await WorkerApi.requestEarningsWithdrawal(bank.version!,
          amount: transferAmount(selected), expectedBalance: payout.expectedAmount, demo: bank.demo,
          reviewedAfter: int.tryParse('${payout.latest?['id']}') ?? 0);
      if (!mounted) return;
      final transfer = result['withdrawal'] as Map?;
      final amount = workerMoney(workerPaise(transfer?['amount']) ?? selected);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(transfer?['status'] == 'paid' && transfer?['demo'] == true
            ? t('$amount demo transfer complete · ••${bank.last4}', '$amount का डेमो ट्रांसफ़र पूरा · ••${bank.last4}')
            : t('$amount set aside. Your payout request is pending.',
            '$amount अलग रखे गए हैं। भुगतान अनुरोध लंबित है।'))),
      );
      await _refresh();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(t('Could not confirm the request. Review your updated balance.',
              'अनुरोध की पुष्टि नहीं हुई। नया बैलेंस जाँचें।'))),
        );
        await _refresh();
      }
    } finally {
      if (mounted) setState(() => _earningsWithdrawalSubmitting = false);
    }
  }

  Future<void> _loadMoreMissionHistory() async {
    if (_missionHistoryLoadingMore || _missionWallet == null) return;
    final current = _missionWallet!;
    final transactionOffset = int.tryParse(
      '${current['transactions_next_offset'] ?? ''}',
    );
    final withdrawalOffset = int.tryParse(
      '${current['withdrawals_next_offset'] ?? ''}',
    );
    if (transactionOffset == null && withdrawalOffset == null) return;

    setState(() => _missionHistoryLoadingMore = true);
    try {
      final next = await WorkerApi.getMissionWallet(
        transactionOffset: transactionOffset ??
            (current['transactions'] as List? ?? const []).length,
        withdrawalOffset: withdrawalOffset ??
            (current['withdrawals'] as List? ?? const []).length,
      );
      if (!mounted || !identical(current, _missionWallet)) return;
      final oldTransactions = (current['transactions'] as List? ?? const [])
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
      final newTransactions = (next['transactions'] as List? ?? const [])
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
      final oldWithdrawals = (current['withdrawals'] as List? ?? const [])
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
      final newWithdrawals = (next['withdrawals'] as List? ?? const [])
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
      setState(() {
        _missionWallet = {
          ...next,
          'transactions': [...oldTransactions, ...newTransactions],
          'withdrawals': [...oldWithdrawals, ...newWithdrawals],
        };
      });
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not load older reward history: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _missionHistoryLoadingMore = false);
    }
  }

  Future<void> _withdrawMissionRewards() async {
    if (_missionWithdrawalSaving || _missionWallet == null) return;
    final balance = workerPaise(_missionWallet!['balance']) ?? 0;
    if (balance <= 0) return;
    final bank = _profile?.bank;
    if (bank == null || bank.version == null) return;
    final selected = await reviewBankPayout(context, bank, balance, rewards: true);
    if (selected == null || !mounted || _missionWithdrawalSaving) return;
    if (_missionWalletError != null || _profile?.bank?.version != bank.version ||
        workerPaise(_missionWallet?['balance']) != balance) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AirwayText.tr(
        'Bank or balance changed. Review the payout again.', 'बैंक या बैलेंस बदल गया है। भुगतान फिर जाँचें।'))));
      return;
    }
    final review = '${bank.version}:$balance:$selected';
    if (_missionWithdrawalReview != review) {
      _missionWithdrawalRequestKey = DateTime.now().microsecondsSinceEpoch.toString();
      _missionWithdrawalReview = review;
    }
    setState(() => _missionWithdrawalSaving = true);
    try {
      final transfer = await WorkerApi.requestMissionWithdrawal(
        transferAmount(selected),
        demo: bank.demo,
        expectedBalance: transferAmount(balance),
        idempotencyKey: _missionWithdrawalRequestKey!,
        bankVersion: bank.version!,
      );
      final amount = workerMoney(workerPaise(transfer['amount']) ?? selected);
      _missionWithdrawalRequestKey = null;
      _missionWithdrawalReview = null;
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(transfer['status'] == 'paid' && bank.demo
            ? AirwayText.tr('$amount demo transfer complete', '$amount का डेमो ट्रांसफ़र पूरा')
            : AirwayText.tr('Check your reward payout history.', 'रिवॉर्ड का भुगतान इतिहास देखें।'))),
      );
      await _refresh();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AirwayText.tr('Could not confirm the withdrawal. Check your bank and reward history.',
            'निकासी की पुष्टि नहीं हुई। बैंक और रिवॉर्ड इतिहास जाँचें।'))),
        );
        await _refresh();
      }
    } finally {
      if (mounted) setState(() => _missionWithdrawalSaving = false);
    }
  }

  Widget _buildMissionRewardsCard() {
    if (_missionWalletError != null) {
      return _SectionErrorCard(message: _missionWalletError!, onRetry: _refresh);
    }
    final data = _missionWallet;
    if (data == null) {
      return _EmptyCard(icon: Icons.emoji_events_outlined,
          title: AirwayText.tr('Loading rewards', 'रिवॉर्ड लोड हो रहे हैं'),
          subtitle: AirwayText.tr('Refresh to see your progress.', 'प्रगति देखने के लिए रीफ़्रेश करें।'));
    }
    final balance = workerPaise(data['balance']) ?? 0;
    final t = AirwayText.tr;
    final withdrawals = (data['withdrawals'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    final transactions = (data['transactions'] as List? ?? const [])
        .whereType<Map>()
        .where((row) => (workerPaise(row['amount']) ?? 0) != 0)
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    final hasBank = _profile?.bank?.version != null;
    final referralCode = data['referral_code']?.toString() ?? '';
    final workerReferrals = (data['worker_referrals'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    final referralReward = double.tryParse('${data['worker_referral_reward_amount'] ?? '150'}') ?? 150;

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: const BoxDecoration(color: WorkerLook.rewardSurface, borderRadius: WorkerLook.corners),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(t('Reward balance', 'रिवॉर्ड बैलेंस'), style: WorkerLook.title.copyWith(color: WorkerLook.reward)),
              const SizedBox(height: 4),
              Text(workerMoney(workerPaise(data['balance'])),
                  style: WorkerLook.page.copyWith(fontSize: 25, color: WorkerLook.reward)),
              Text(t('Separate from job earnings', 'काम की कमाई से अलग'), style: WorkerLook.small),
              if (balance > 0 && hasBank) ...[
                const SizedBox(height: 12),
                FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: WorkerLook.reward),
                  onPressed: _missionWithdrawalSaving ? null : _withdrawMissionRewards,
                  icon: _missionWithdrawalSaving
                      ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.payments_outlined, size: 18),
                  label: Text(t('Transfer rewards to bank', 'रिवॉर्ड बैंक में भेजें'), textAlign: TextAlign.center),
                ),
              ],
            ]),
          ),
          if (balance > 0) ...[
            const SizedBox(height: 10),
            _payoutAccount(),
          ],
          const SizedBox(height: 16),
          WorkerGoals(data),
          const SizedBox(height: 18),
          Text(t('Invite another worker', 'दूसरे वर्कर को आमंत्रित करें'), style: WorkerLook.heading),
          const SizedBox(height: 6),
          if (data['worker_referral_active'] != false)
              Text(t('Share your code. Earn a reward when an approved worker completes 5 eligible jobs over ₹500.',
                  'अपना कोड शेयर करें। स्वीकृत वर्कर के ₹500 से अधिक के 5 योग्य काम पूरे होने पर रिवॉर्ड मिलेगा।'),
                  style: TextStyle(color: WorkerLook.muted, fontSize: 11, height: 1.4)),
              const SizedBox(height: 10),
              if (data['worker_referral_active'] != false && referralCode.isNotEmpty) Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(color: const Color(0xFFF7F5F0), borderRadius: BorderRadius.circular(12)),
                child: Row(children: [
                  Expanded(child: Text(referralCode, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, letterSpacing: 1.2))),
                  IconButton(
                    tooltip: t('Copy referral code', 'रेफ़रल कोड कॉपी करें'),
                    onPressed: referralCode.isEmpty ? null : () async {
                      await Clipboard.setData(ClipboardData(text: referralCode));
                      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t('Code copied.', 'कोड कॉपी हो गया।'))));
                    },
                    icon: const Icon(Icons.copy_rounded),
                  ),
                ]),
              ),
              const SizedBox(height: 5),
              Text(
                data['worker_referral_active'] == false
                    ? t('Referrals paused', 'रेफ़रल अभी रुके हैं')
                    : '${t('Per referral', 'प्रति रेफ़रल')} · ${workerMoney(workerPaise(referralReward.toStringAsFixed(2)))}',
                style: const TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF315C46)),
              ),
              for (final referral in workerReferrals)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.person_add_alt_1_rounded, color: Color(0xFF315C46)),
                  title: Text(referral['worker_name']?.toString() ?? 'Invited worker',
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: Text(
                    referral['status'] == 'rewarded'
                        ? 'Reward credited · ₹${referral['reward_amount'] ?? referralReward}'
                        : referral['status'] == 'awaiting_approval'
                            ? 'Waiting for admin approval'
                            : referral['status'] == 'application_not_submitted'
                                ? 'Worker has not submitted an application'
                                : referral['status'] == 'not_eligible'
                                    ? 'Worker is not currently approved'
                                    : '${referral['eligible_jobs_count'] ?? 0}/5 eligible services completed',
                  ),
                  trailing: referral['rewarded'] == true
                      ? const Icon(Icons.check_circle, color: AirwayColors.success)
                      : Text('${referral['eligible_jobs_count'] ?? 0}/5',
                          style: const TextStyle(fontWeight: FontWeight.w700)),
                ),
          if (transactions.isNotEmpty) ...[
            const Divider(height: 22),
            Text(AirwayText.tr('Reward transaction history', 'रिवॉर्ड लेन-देन का इतिहास'),
                style: const TextStyle(fontWeight: FontWeight.w700)),
            for (final item in transactions) WorkerRewardRow(item),
          ],
          if (withdrawals.isNotEmpty || (workerPaise(data['total_earned']) ?? 0) > 0) ...[
            const Divider(height: 24),
            Text(t('Reward payouts', 'रिवॉर्ड भुगतान'), style: WorkerLook.heading),
            WorkerAmounts(t('Total earned', 'कुल रिवॉर्ड'), workerMoney(workerPaise(data['total_earned']))),
            WorkerAmounts(t('Transferred', 'खाते में मिला'), workerMoney(workerPaise(data['total_withdrawn']))),
            for (final row in withdrawals) WorkerRewardRow(row, request: true),
          ],
          if (data['transactions_next_offset'] != null ||
              data['withdrawals_next_offset'] != null) ...[
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: _missionHistoryLoadingMore ? null : _loadMoreMissionHistory,
                child: _missionHistoryLoadingMore
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(AirwayText.tr('Load older history', 'पुराना इतिहास देखें')),
              ),
            ),
          ],
        ]),
      ),
    );
  }

  void _openEarningHistory(String? status) {
    FocusScope.of(context).unfocus();
    setState(() {
      _earningTab = 1;
      _historyStatus = status;
      _earningSearch.clear();
    });
  }

  Widget _buildEarningsTab() {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      WorkerEarningsTabs(
        selected: _earningTab,
        onChange: (index) {
          FocusScope.of(context).unfocus();
          setState(() {
            _earningTab = index;
            _historyStatus = null;
          });
        },
      ),
      Expanded(child: _earningContent()),
    ]);
  }

  Widget _earningContent() {
    final t = AirwayText.tr;
    if (_earningTab == 2) return _page([_buildMissionRewardsCard()]);
    if (_earningsError != null) {
      return _page([_SectionErrorCard(message: _earningsError!, onRetry: _refresh)]);
    }
    if (_earningTab == 1) {
      final query = _earningSearch.text.trim().toLowerCase().replaceFirst(RegExp(r'^#(?=\d)'), '');
      final filtered = _earnings.where((row) {
        if (_historyStatus == 'weekly') {
          if (row['settlement_batch_id'] == null || row['status'] != 'available') return false;
        } else if (_historyStatus != null && row['status'] != _historyStatus) {
          return false;
        }
        return query.isEmpty ||
            ['service_title', 'booking_id', 'earning_reference', 'payment_reference', 'payout_reference']
                .any((key) => (row[key]?.toString() ?? '').toLowerCase().contains(query));
      }).toList();
      return _page([
        if (_historyStatus != null)
          Align(alignment: Alignment.centerLeft, child: InputChip(
            label: Text(_historyStatus == 'weekly' ? t('Weekly payout', 'साप्ताहिक भुगतान')
                : _historyStatus == 'pending' ? t('Estimated earnings', 'अनुमानित कमाई') : t('On hold', 'रोक लगी है')),
            onDeleted: () => setState(() => _historyStatus = null),
            deleteButtonTooltipMessage: t('Show all earnings', 'सारी कमाई देखें'),
          )),
        _searchField(_earningSearch, t('Service, booking ID or reference', 'सेवा, बुकिंग आईडी या रेफ़रेंस')),
        const SizedBox(height: 12),
        if (_earningsNextOffset != null)
          Padding(padding: const EdgeInsets.only(bottom: 10), child: Text(
            t('Searching loaded earnings. Load older records below to include them.',
              'खोज लोड की गई कमाई में है। पुराने रिकॉर्ड नीचे से लोड करें।'),
            style: WorkerLook.small,
          )),
        if (filtered.isEmpty && (query.isNotEmpty || _historyStatus != null))
          _EmptyCard(
            icon: Icons.search_off_rounded,
            title: t('No matching earnings', 'कमाई नहीं मिली'),
            subtitle: _earningsNextOffset != null
                ? t('Load older earnings below to search more jobs.', 'और काम देखने के लिए पुरानी कमाई लोड करें।')
                : t('Try a different search or clear the filter.', 'दूसरा नाम खोजें या फ़िल्टर हटाएँ।'),
          )
        else if (_earnings.isEmpty)
          _EmptyCard(
            icon: Icons.account_balance_wallet_outlined,
            title: t('No settled earnings yet', 'अभी कोई सेटलमेंट नहीं हुआ'),
            subtitle: t('Verified earnings appear after payment settles.', 'भुगतान पूरा होने के बाद कमाई यहाँ दिखेगी।'),
          )
        else
          for (final row in filtered)
            WorkerEarningRow(row, key: ValueKey(row['id'])),
        if (_earningsNextOffset != null) ...[
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton(
              onPressed: _earningsHistoryLoadingMore ? null : _loadMoreEarnings,
              child: _earningsHistoryLoadingMore
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(AirwayText.tr('Load older earnings', 'पुरानी कमाई देखें')),
            ),
          ),
        ],
        const SizedBox(height: 8),
      ]);
    }
    return _page([
      WorkerEarningsOverview(
        payout: _payout, account: _payoutAccount(),
        busy: _earningsWithdrawalSubmitting,
        onRequest: _requestEarningsWithdrawal,
        onHistory: _openEarningHistory,
        onRetry: _refresh,
      ),
    ]);
  }

  Widget _buildProfileTab(WorkerProfile profile) {
    final hi = AirwayLocale.current.languageCode == 'hi';
    final t = AirwayText.tr;
    final photo = _photoUrl(profile);
    final services = profile.serviceItems;
    Future<void> settings(Widget page) async {
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));
      if (mounted) await _refresh();
    }

    Widget option(IconData icon, String title, VoidCallback action) => ListTile(
      leading: Icon(icon),
      title: Text(title, style: WorkerLook.title),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: action,
    );

    return _page([
      Card(clipBehavior: Clip.antiAlias, child: Column(children: [
        Ink(
          decoration: const BoxDecoration(gradient: AirwayColors.heroGradient),
          child: InkWell(onTap: _editProfile, child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(children: [
              CircleAvatar(
                radius: 28, backgroundColor: Colors.white,
                foregroundImage: photo == null ? null : NetworkImage(photo),
                onForegroundImageError: photo == null ? null : (_, __) {},
                child: const Icon(Icons.person_rounded, size: 28, color: WorkerLook.green),
              ),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(profile.name?.trim().isNotEmpty == true ? profile.name! : t('AIRway Worker', 'AIRway वर्कर'),
                    style: WorkerLook.heading),
                Text(profile.phone ?? t('Phone not available', 'फ़ोन उपलब्ध नहीं'), style: WorkerLook.small),
                const SizedBox(height: 5),
                Wrap(spacing: 6, runSpacing: 6, children: [
                  WorkerTag(t('Verified worker', 'सत्यापित वर्कर'), icon: Icons.verified_rounded),
                  if (profile.hasRatings)
                    WorkerTag('${profile.ratingAvg!.toStringAsFixed(1)} · ${profile.ratingCount}', icon: Icons.star_rounded),
                ]),
              ])),
              Tooltip(message: t('Edit work profile', 'वर्क प्रोफ़ाइल बदलें'),
                  child: const Icon(Icons.edit_outlined, size: 18, color: WorkerLook.green)),
            ]),
          )),
        ),
      ])),
      _ratingCard(profile),
      _sectionHeading(t('Work settings', 'काम की सेटिंग')),
      Card(
        child: Column(children: [
          option(Icons.place_outlined, t('Manage work location', 'काम की लोकेशन बदलें'),
              () => settings(const WorkLocationScreen())),
          const Divider(height: 1, indent: 56),
          option(Icons.schedule_outlined, t('Working hours', 'कार्य समय'),
              () => settings(const WorkerAvailabilitySettingsScreen())),
          const Divider(height: 1, indent: 56),
          option(Icons.event_busy_outlined, t('Leave management', 'छुट्टी प्रबंधन'),
              () => settings(const WorkerLeaveScreen())),
          const Divider(height: 1, indent: 56),
          option(Icons.inbox_outlined, t('Job requests', 'काम के अनुरोध'), _openOffers),
          const Divider(height: 1, indent: 56),
          option(Icons.account_balance_wallet_outlined, t('Earnings & payouts', 'कमाई और भुगतान'), _showPayouts),
          const Divider(height: 1, indent: 56),
          ListTile(
            leading: const Icon(Icons.category_outlined),
            title: Text(t('My services', 'मेरी सेवाएँ'), style: TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(t('${services.length} services selected', '${services.length} सेवाएँ चुनी गईं')),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: _manageServices,
          ),
          if (services.isNotEmpty) const Divider(height: 1),
          if (services.isNotEmpty)
            ExpansionTile(
              key: const PageStorageKey<String>('worker_dashboard_selected_services_expansion'),
              leading: const Icon(Icons.visibility_outlined),
              title: Text(t('View selected services', 'चुनी गई सेवाएँ देखें')),
              children: services.map((item) => ListTile(
                dense: true,
                leading: const Icon(Icons.check_circle_outline, size: 18),
                title: Text(item['service_title']?.toString() ?? t('Service', 'सेवा')),
                subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  if (item['capabilities'] is List && (item['capabilities'] as List).isNotEmpty)
                    Text((item['capabilities'] as List).join(', '), maxLines: 2, overflow: TextOverflow.ellipsis),
                  if (item['certification'] is Map && item['certification']['verified'] == true)
                    Text(t("Training verified · ${item['certification']['valid_until']}", "प्रशिक्षण सत्यापित · ${item['certification']['valid_until']}")),
                  if (item['certification'] is Map && item['certification']['required'] == true && item['certification']['verified'] != true)
                    Text(t('Training certificate required for new requests', 'नए अनुरोधों के लिए प्रशिक्षण प्रमाणपत्र चाहिए')),
                ]),
              )).toList(),
            ),
        ]),
      ),
      _payoutAccount(),
      const SizedBox(height: 8),
      Card(child: ExpansionTile(
        key: const PageStorageKey('worker-details'),
        leading: const WorkerIcon(Icons.badge_outlined),
        title: Text(t('Work profile', 'वर्क प्रोफ़ाइल')),
        subtitle: Text(t('Rating, documents and main address', 'रेटिंग, दस्तावेज़ और मुख्य पता')),
        children: [
          _detailTile(Icons.star_outline_rounded, t('Rating', 'रेटिंग'), !profile.hasRatings ? t('Not rated yet', 'अभी रेटिंग नहीं') : profile.ratingAvg!.toStringAsFixed(1)),
          if (profile.performance.isNotEmpty) ...[
            _detailTile(Icons.insights_outlined, t('90-day performance', '90 दिन का प्रदर्शन'),
              profile.performance['score'] == null ? t('More verified visits and ratings needed', 'अधिक सत्यापित विज़िट और रेटिंग चाहिए') : "${profile.performance['score']} / 100"),
            if (profile.performance['on_time_percent'] != null)
              _detailTile(Icons.schedule_outlined, t('On-time verified arrivals', 'समय पर सत्यापित आगमन'),
                "${profile.performance['on_time_percent']}% · ${profile.performance['verified_visits']}"),
          ],
          _detailTile(Icons.work_history_outlined, t('Experience', 'अनुभव'), t('${profile.experienceYears ?? 0} years', '${profile.experienceYears ?? 0} वर्ष')),
          _detailTile(Icons.school_outlined, t('Qualification', 'योग्यता'), profile.qualification?.isNotEmpty == true ? profile.qualification! : t('Not added', 'जोड़ा नहीं गया')),
          _detailTile(Icons.home_outlined, t('Residential address', 'निवास का पता'), profile.residentialAddress?.isNotEmpty == true ? profile.residentialAddress! : t('Not added', 'जोड़ा नहीं गया')),
          _detailTile(Icons.location_on_outlined, t('Landmark', 'पहचान स्थल'), profile.landmark?.isNotEmpty == true ? profile.landmark! : t('Not added', 'जोड़ा नहीं गया')),
          _detailTile(Icons.handyman_outlined, t('Tools / equipment', 'औज़ार / उपकरण'), profile.equipmentDetails?.isNotEmpty == true ? profile.equipmentDetails! : t('Not added', 'जोड़ा नहीं गया')),
          _detailTile(Icons.verified_user_outlined, t('Application', 'आवेदन'), t('Approved', 'स्वीकृत')),
          if (profile.bio?.isNotEmpty == true) _detailTile(Icons.person_outline_rounded, t('About your work', 'आपके काम के बारे में'), profile.bio!),
          if (profile.documents.isNotEmpty) _detailTile(
            Icons.description_outlined,
            t('Verification documents', 'सत्यापन दस्तावेज़'),
            profile.documents.map((item) {
              final type = item['doc_type']?.toString() ?? t('Document', 'दस्तावेज़');
              final status = item['status']?.toString() ?? 'pending';
              return '$type: $status';
            }).join(', '),
          ),
          _detailTile(Icons.map_outlined, t('Service radius', 'सेवा की दूरी'),
              !profile.hasBasePin
                  ? t('Add a pin in Manage work location', 'काम की लोकेशन में पिन जोड़ें')
                  : [if (profile.zones.isNotEmpty) profile.zones.first,
               t('40 km from registered pin', 'रजिस्टर्ड पिन से 40 किमी')].join(' · ')),
          if (profile.schedules.isNotEmpty) _detailTile(
            Icons.schedule_outlined,
            t('Working hours', 'कार्य समय'),
            profile.schedules.map((item) {
              final day = item['weekday_display']?.toString() ?? '';
              final start = item['start_time']?.toString() ?? '';
              final end = item['end_time']?.toString() ?? '';
              final range = start.length >= 5 && end.length >= 5
                  ? '${start.substring(0, 5)}–${end.substring(0, 5)}'
                  : '';
              return [day, range].where((value) => value.isNotEmpty).join(' ');
            }).join(', '),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 14),
            child: OutlinedButton.icon(onPressed: _editProfile, icon: const Icon(Icons.edit_outlined),
                label: Text(t('Edit profile details', 'प्रोफ़ाइल विवरण संपादित करें'))),
          ),
        ],
      )),
      _sectionHeading(t('Account settings', 'खाता सेटिंग')),
      Card(
        child: Column(children: [
          ListTile(
            leading: const Icon(Icons.person_outline_rounded),
            title: Text(hi ? 'व्यक्तिगत जानकारी' : 'Personal information'),
            subtitle: Text(hi ? 'खाते का नाम, ईमेल, फोटो और पंजीकृत फ़ोन' : 'Account name, email, photo and registered phone'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: _editAccountProfile,
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.notifications_outlined),
            title: Text(hi ? 'सूचना प्राथमिकताएँ' : 'Notification preferences'),
            subtitle: Text(hi ? 'इस डिवाइस पर पुश नोटिफिकेशन नियंत्रित करें' : 'Control push notifications on this device'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: _openNotificationPreferences,
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.tune_rounded),
            title: Text(hi ? 'ऐप प्राथमिकताएँ' : 'App preferences'),
            subtitle: Text(hi ? 'भाषा सेटिंग' : 'Language settings'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const AccountPreferencesScreen()),
            ),
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.description_outlined),
            title: Text(hi ? 'नियम और गोपनीयता' : 'Terms & Privacy'),
            subtitle: Text(hi ? 'AIRway के नियम और गोपनीयता जानकारी पढ़ें' : 'Read AIRway terms and privacy information'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const LegalDocumentsScreen()),
            ),
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.security_outlined),
            title: Text(hi ? 'पासवर्ड और सुरक्षा' : 'Password & security'),
            subtitle: Text(hi ? 'अपने खाते का पासवर्ड बदलें या सेट करें' : 'Change or set your account password'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const AccountSecurityScreen()),
            ),
          ),
        ]),
      ),
      Card(
        child: ListTile(
          leading: const Icon(Icons.support_agent_outlined),
          title: Text(hi ? 'मदद और सहायता' : 'Help & Support'),
          subtitle: Text(hi ? 'जॉब ऑफ़र, वर्क प्रोफ़ाइल और कमाई में सहायता' : 'Guidance for job offers, work profile and earnings'),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => HelpSupportScreen(
                workerMode: true,
                onPrimaryAction: _showJobs,
                onSecondaryAction: _showPayouts,
              ),
            ),
          ),
        ),
      ),
      _sectionHeading(t('Switch account or mode', 'खाता या मोड बदलें')),
      Card(
        child: Column(children: [
          ListTile(leading: const Icon(Icons.storefront_outlined), title: Text(hi ? 'कस्टमर मोड में जाएँ' : 'Switch to Customer'), subtitle: Text(hi ? 'इसी खाते से कस्टमर होम पर लौटें' : 'Return to Customer Home with this account'), trailing: const Icon(Icons.chevron_right_rounded), onTap: _switchToCustomerMode),
          const Divider(height: 1),
          ListTile(leading: const Icon(Icons.switch_account_outlined), title: Text(hi ? 'खाता बदलें' : 'Switch Account'), subtitle: Text(hi ? 'साइन आउट करके दूसरा खाता उपयोग करें' : 'Sign out and use another account'), trailing: const Icon(Icons.chevron_right_rounded), onTap: () => _endSession(switchAccount: true)),
          const Divider(height: 1),
          ListTile(leading: Icon(Icons.logout_rounded, color: AirwayColors.error), title: Text(hi ? 'लॉग आउट' : 'Log out', style: TextStyle(color: AirwayColors.error)), subtitle: Text(hi ? 'AIRway से सुरक्षित रूप से साइन आउट करें' : 'Securely sign out of AIRway'), onTap: () => _endSession(switchAccount: false)),
        ]),
      ),
      TextButton(
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const AccountDeletionScreen()),
        ),
        child: Text(t('Delete account', 'खाता हटाने का अनुरोध'), style: WorkerLook.small),
      ),
    ]);
  }

  Widget _overview(WorkerProfile profile, int requests, int today) {
    final t = AirwayText.tr;
    final online = profile.isOnline;
    final payout = _earningsError == null ? _payout.balance : '—';
    Widget metric(String value, String label, VoidCallback onTap) => Expanded(
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 13),
          child: Column(children: [
            FittedBox(fit: BoxFit.scaleDown, child: Text(value, style: WorkerLook.heading)),
            const SizedBox(height: 3),
            Text(label, style: WorkerLook.small, textAlign: TextAlign.center),
          ]),
        ),
      ),
    );
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(children: [
        AnimatedContainer(
          duration: WorkerLook.motion(context, 220),
          color: online ? WorkerLook.forest : WorkerLook.soft,
          padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
          child: Row(children: [
            Icon(online ? Icons.wifi_rounded : Icons.wifi_off_rounded,
                color: online ? Colors.white : WorkerLook.green, size: 22),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(online ? t('Online', 'ऑनलाइन') : t('Offline', 'ऑफ़लाइन'),
                  style: WorkerLook.heading.copyWith(color: online ? Colors.white : WorkerLook.forest)),
              const SizedBox(height: 2),
              Text(!profile.hasBasePin
                  ? t('Set a work pin in Profile to receive requests', 'रिक्वेस्ट के लिए प्रोफ़ाइल में पिन जोड़ें')
                  : kIsWeb && online ? t('Keep AIRway open for requests', 'रिक्वेस्ट के लिए AIRway खुला रखें')
                  : kIsWeb ? t('Go online to accept', 'स्वीकारने के लिए ऑनलाइन हों')
                  : online ? t('Ready for new requests', 'नई रिक्वेस्ट के लिए उपलब्ध')
                  : t('Alerts on · Go online to accept', 'अलर्ट चालू · स्वीकारने के लिए ऑनलाइन हों'),
                  style: WorkerLook.small.copyWith(color: online ? Colors.white : WorkerLook.muted)),
            ])),
            const SizedBox(width: 8),
            if (_availabilitySaving)
              SizedBox.square(dimension: 22, child: CircularProgressIndicator(
                strokeWidth: 2, color: online ? Colors.white : WorkerLook.green,
              ))
            else
              Semantics(label: t('Available for work', 'काम के लिए उपलब्ध'), child: Switch(
                value: online, onChanged: _toggleAvailability,
                activeTrackColor: Colors.white, activeThumbColor: WorkerLook.green,
              )),
          ]),
        ),
        Row(children: [
          metric(_offersError == null ? '$requests' : '—', t('Requests', 'रिक्वेस्ट'), _openOffers),
          const SizedBox(height: 26, child: VerticalDivider(width: 1)),
          metric(_jobsError == null ? '$today' : '—', t('Today', 'आज के काम'), () => _showJobs(today: true)),
          const SizedBox(height: 26, child: VerticalDivider(width: 1)),
          metric(payout, t('Payout balance', 'भुगतान बैलेंस'), _showPayouts),
        ]),
      ]),
    );
  }

  Future<void> _openOfferMap(WorkerOffer offer) async {
    final latitude = offer.addressLatitude;
    final longitude = offer.addressLongitude;
    final query = latitude != null && longitude != null
        ? '$latitude,$longitude'
        : (offer.serviceAddress?.trim() ?? '');
    if (query.isEmpty) return;
    final uri = Uri.https('www.google.com', '/maps/search/', {'api': '1', 'query': query});
    final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AirwayText.tr('Could not open Maps.', 'Maps नहीं खुल सका।'))));
    }
  }

  Future<void> _respondToOfferFromHome(WorkerOffer offer, {required bool accept}) async {
    if (_offerActionsInProgress.contains(offer.id) || offer.currentStatus != WorkerOffer.pending ||
        (accept ? !offer.canAccept || offer.workerPayout == null : !offer.canDecline)) return;
    setState(() => _offerActionsInProgress.add(offer.id));
    try {
      int? assignmentId;
      if (accept) {
        assignmentId = await WorkerApi.acceptOffer(offer.id);
      } else {
        await WorkerApi.declineOffer(offer.id);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(accept
            ? AirwayText.tr('Service accepted. Your job is confirmed.', 'सेवा स्वीकार हो गई। आपका काम कन्फ़र्म है।')
            : AirwayText.tr('Request rejected.', 'रिक्वेस्ट अस्वीकार कर दी गई।')),
      ));
      await _afterOffer(assignmentId);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(AirwayText.tr('Could not respond: $error', 'जवाब नहीं भेज सके: $error')),
      ));
      await _refresh();
    } finally {
      if (mounted) setState(() => _offerActionsInProgress.remove(offer.id));
    }
  }

  Widget _buildOfferPreview(WorkerOffer offer) {
    final serviceName = offer.serviceTitle?.trim().isNotEmpty == true
        ? offer.serviceTitle!.trim()
        : AirwayText.tr('Service request', 'सर्विस रिक्वेस्ट');
    final when = offer.scheduledAt == null
        ? AirwayText.tr('Schedule to be confirmed', 'समय की पुष्टि बाकी है')
        : _dateLabel(offer.scheduledAt);
    final address = offer.serviceAddress?.trim() ?? '';

    final t = AirwayText.tr;
    final payout = offer.workerPayout;
    return Card(
      key: ValueKey('offer-${offer.id}'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          WorkerServiceHeading(
            title: serviceName, variant: offer.variantTitle, image: offer.serviceImageUrl,
            reference: '${t('Booking', 'बुकिंग')} #${offer.bookingId}',
          ),
          const SizedBox(height: 10),
          JobPay(payout?.toStringAsFixed(2),
              label: t('Estimated service earnings', 'सेवा की अनुमानित कमाई'), rewards: offer.eligibleRewardJobs),
          const SizedBox(height: 10),
          WorkerInfo(Icons.schedule_rounded, '$when · ${offer.expectedDurationMinutes} ${t('min', 'मिनट')}'),
          if (offer.expiresAt != null || offer.scheduledAt != null)
            WorkerOfferClock(deadline: offer.expiresAt ?? offer.scheduledAt!),
          OfferDistance(offer),
          if (address.isNotEmpty) WorkerInfo(Icons.location_on_outlined, address, lines: 2),
          if (offer.orderServices.length > 1)
            WorkerInfo(Icons.list_alt_outlined, t('${offer.orderServices.length} services in this appointment',
                'इस अपॉइंटमेंट में ${offer.orderServices.length} सेवाएँ')),
          if (offer.quantity > 1)
            WorkerInfo(Icons.format_list_numbered_rounded, t('Quantity · ${offer.quantity}', 'मात्रा · ${offer.quantity}')),
          if (offer.serviceMaterialRequirements.isNotEmpty)
            WorkerInfo(Icons.home_repair_service_outlined,
                t('Bring: ${offer.serviceMaterialRequirements.join(", ")}', 'लाएँ: ${offer.serviceMaterialRequirements.join(", ")}'), lines: 2),
          if (offer.bookingNotes?.trim().isNotEmpty == true)
            WorkerInfo(Icons.message_outlined, offer.bookingNotes!, lines: 2),
          if ((offer.customerReputation['customer_rating_count'] as num? ?? 0) > 0)
            WorkerInfo(Icons.star_outline_rounded, '${t('Customer rating', 'ग्राहक रेटिंग')} · ${offer.customerReputation['customer_rating_average']}/5'),
          Wrap(spacing: 6, children: [
            TextButton.icon(
              onPressed: () => _openOffers(focusOfferId: offer.id),
              icon: const Icon(Icons.receipt_long_outlined, size: 17),
              label: Text(t('Full details', 'पूरी जानकारी')),
            ),
            if (address.isNotEmpty) TextButton.icon(
              onPressed: () => _openOfferMap(offer),
              icon: const Icon(Icons.directions_outlined, size: 17),
              label: Text(t('Map', 'मैप')),
            ),
          ]),
          if (_offerActionsInProgress.contains(offer.id))
            const Center(child: CircularProgressIndicator())
          else
            WorkerActions(
              secondary: offer.canDecline ? OutlinedButton(
                onPressed: () => _respondToOfferFromHome(offer, accept: false),
                child: Text(t('Decline', 'मना करें')),
              ) : null,
              primary: offer.requiresOnline ? FilledButton(
                onPressed: _availabilitySaving ? null : () => _toggleAvailability(true),
                child: Text(t('Go online to accept', 'स्वीकारने के लिए ऑनलाइन हों'),
                    textAlign: TextAlign.center),
              ) : FilledButton(
                onPressed: offer.canAccept && payout != null
                    ? () => _respondToOfferFromHome(offer, accept: true) : null,
                child: Text(payout == null ? t('Service pay unavailable', 'कमाई अभी उपलब्ध नहीं है')
                    : t('Accept job', 'काम स्वीकार करें')),
              ),
            ),
        ]),
      ),
    );
  }

  Widget _detailTile(IconData icon, String title, String value) {
    return ListTile(
      leading: Icon(icon, size: 20), title: Text(title), subtitle: Text(value),
    );
  }

  Widget _sectionHeading(String title, {String? action, VoidCallback? onAction}) {
    return Padding(
      padding: EdgeInsets.symmetric(vertical: action == null ? 10 : 1),
      child: Row(children: [
        Expanded(child: Text(title, style: WorkerLook.heading)),
        if (action != null) Flexible(child: Align(
          alignment: Alignment.centerRight,
          child: TextButton(onPressed: onAction, child: Text(action)),
        )),
      ]),
    );
  }

  Widget _buildJobPreview(Map<String, dynamic> job) {
    final assignmentId = int.tryParse(job['id']?.toString() ?? '');
    final status = job['status']?.toString();
    final start = jobStart(job);
    final showStartOtp = job['arrived_at'] != null &&
        (status == 'assigned' || status == 'confirmed') && assignmentId != null;
    final adminReviewPending =
        job['start_otp_exception_status']?.toString() == 'pending';
    final t = AirwayText.tr;
    final label = showStartOtp ? t('Enter OTP', 'OTP डालें') : switch (status) {
      'in_progress' => t('In progress', 'काम जारी'),
      'completed' => t('Completed', 'पूरा हुआ'),
      'cancelled' => t('Cancelled', 'रद्द'),
      'expired' => t('Expired', 'समय समाप्त'),
      'rejected' => t('Rejected', 'अस्वीकृत'),
      'pending' => t('Pending', 'लंबित'),
      'disputed' => t('In dispute', 'विवाद जारी'),
      'confirmed' => t('Confirmed', 'तय हुआ'),
      'assigned' => t('Assigned', 'सौंपा गया'),
      _ => status ?? t('Job', 'काम'),
    };
    return Card(
      key: ValueKey('assignment-$assignmentId'),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          InkWell(
            onTap: assignmentId == null || status == 'cancelled' ? null : () => _openAssignedJobs(assignmentId: assignmentId),
            child: Padding(padding: const EdgeInsets.all(14), child: Row(children: [
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Wrap(spacing: 10, runSpacing: 5, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  WorkerTag(label, color: showStartOtp ? WorkerLook.amber
                      : isClosedJob(job) ? WorkerLook.muted : WorkerLook.green),
                  Text('#${job['booking_id'] ?? job['id']}', style: WorkerLook.small),
                ]),
                const SizedBox(height: 9),
                Text(job['service_title']?.toString() ?? t('Service job', 'सर्विस'), style: WorkerLook.heading),
                const SizedBox(height: 5),
                if (job['worker_payout'] != null && (!isClosedJob(job) || status == 'completed'))
                  JobPay(job['worker_payout'],
                    label: isClosedJob(job) ? t('Service earnings', 'सेवा की कमाई')
                        : t('Estimated service earnings', 'सेवा की अनुमानित कमाई'), rewards: isClosedJob(job) ? 0
                      : int.tryParse('${job['eligible_reward_jobs']}') ?? 0),
                WorkerInfo(Icons.calendar_month_outlined, _dateLabel(job['scheduled_at'])),
                if (start != null && awaitingVisit(job))
                  Padding(padding: const EdgeInsets.only(top: 6), child: VisitCountdown(start, _jobClock)),
                if (status == 'cancelled' && job['cancelled_at'] != null)
                  WorkerInfo(Icons.account_balance_wallet_outlined, job['travel_review'] == true
                    ? t('₹70 travel pay under review', '₹70 यात्रा भुगतान की जाँच जारी है')
                    : (workerPaise(job['worker_payout']) ?? 0) > 0
                      ? t('₹70 travel pay added', '₹70 यात्रा भुगतान जोड़ा गया')
                      : t('Customer cancelled · ₹0 for this service', 'ग्राहक ने रद्द किया · इस सेवा के लिए ₹0')),
                if (job['address']?.toString().trim().isNotEmpty == true && !isClosedJob(job))
                  WorkerInfo(Icons.location_on_outlined, job['address'].toString(), lines: 2),
              ])),
              const SizedBox(width: 6),
              if (status != 'cancelled') const Icon(Icons.chevron_right_rounded, size: 20, color: WorkerLook.muted),
            ])),
          ),
          if (showStartOtp)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 4),
              child: WorkerStartOtp(
                key: ValueKey(assignmentId), assignmentId: assignmentId,
                adminReviewPending: adminReviewPending,
                onChanged: () async {
                  if (mounted) await _refresh();
                },
              ),
            ),
        ],
      ),
    );
  }

  String _dateLabel(dynamic value) {
    final parsed = DateTime.tryParse(value?.toString() ?? '');
    if (parsed == null) return AirwayText.tr('Date unavailable', 'तारीख उपलब्ध नहीं है');
    final local = parsed.toLocal();
    final date = DateFormat(local.year == DateTime.now().year ? 'd MMM' : 'd MMM yyyy').format(local);
    return '$date · ${TimeOfDay.fromDateTime(local).format(context)}';
  }
}

class _EmptyCard extends StatelessWidget {
  const _EmptyCard({
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 0),
        child: WorkerIntro(icon, title, subtitle),
      ),
    );
  }
}

class _SectionErrorCard extends StatelessWidget {
  const _SectionErrorCard({
    required this.message,
    required this.onRetry,
  });

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTile(
        leading: const Icon(Icons.cloud_off_outlined, color: Colors.orange),
        title: Text(AirwayText.tr('This section could not be loaded', 'यह सेक्शन लोड नहीं हो सका')),
        subtitle: Text(message, maxLines: 3, overflow: TextOverflow.ellipsis),
        trailing: IconButton(
          tooltip: AirwayText.tr('Retry', 'फिर कोशिश करें'),
          onPressed: onRetry,
          icon: const Icon(Icons.refresh),
        ),
      ),
    );
  }
}
