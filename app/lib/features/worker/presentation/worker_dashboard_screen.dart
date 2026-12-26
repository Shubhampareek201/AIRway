import 'dart:async';
import 'package:airway/features/worker/presentation/widgets/worker_start_otp.dart';
import 'package:flutter/material.dart';
import 'package:airway/features/worker/presentation/worker_ui.dart';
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
  String? _missionWithdrawalAmount;
  int _selectedTab = 0;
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
  final Set<int> _knownOfferIds = {};
  final Set<int> _offerActionsInProgress = {};
  bool _incomingOfferDialogOpen = false;
  StreamSubscription<RemoteMessage>? _pushOpenSubscription;
  StreamSubscription<RemoteMessage>? _pushForegroundSubscription;

  bool _showHistory = false;
  List<String> get _tabTitles => [
    AirwayText.tr('Home', 'होम'), AirwayText.tr('Jobs', 'काम'),
    AirwayText.tr('Earnings', 'कमाई'), AirwayText.tr('Profile', 'प्रोफ़ाइल'),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    PushNotificationService.initializeForAuthenticatedUser().catchError((_) {});
    _pushOpenSubscription = FirebaseMessaging.onMessageOpenedApp.listen(_handlePushOpen);
    _pushForegroundSubscription = FirebaseMessaging.onMessage.listen(_handlePushOpen);
    FirebaseMessaging.instance.getInitialMessage().then((message) {
      if (message != null) _handlePushOpen(message);
    });
    _loadDashboard().then((_) {
      if (!mounted) return;
      _knownOfferIds.addAll(_offers.map((offer) => offer.id));
      _startOfferPolling();
      final recentOffers = _offers.where((offer) =>
          offer.currentStatus == WorkerOffer.pending &&
          (offer.expiresAt == null || offer.expiresAt!.isAfter(DateTime.now())) &&
          DateTime.now().difference(offer.offeredAt).abs() <= const Duration(minutes: 5)).toList();
      if (recentOffers.isNotEmpty) {
        _knownOfferIds.removeAll(recentOffers.map((offer) => offer.id));
        _knownOfferIds.add(recentOffers.first.id);
        _showIncomingOffer(recentOffers.first);
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _offerPollTimer?.cancel();
    _expiryTimer?.cancel();
    _pushOpenSubscription?.cancel();
    _pushForegroundSubscription?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _pollNewOffers();
  }

  Future<void> _handlePushOpen(RemoteMessage message) async {
    if (message.data['notification_kind'] != 'worker_offer' || !mounted) return;
    final offerId = int.tryParse(message.data['offer_id']?.toString() ?? '');
    try {
      final latest = await WorkerApi.getJobOffers();
      if (!mounted) return;
      setState(() => _replaceOffers(latest));
      final matching = latest.where((item) =>
          item.id == offerId && item.currentStatus == WorkerOffer.pending).toList();
      if (matching.isNotEmpty) {
        if (!_incomingOfferDialogOpen) {
          _knownOfferIds.add(matching.first.id);
          await _showIncomingOffer(matching.first);
        }
      } else {
        _openOffers(focusOfferId: offerId);
      }
    } catch (_) {
      if (mounted) _openOffers(focusOfferId: offerId);
    }
  }

  void _startOfferPolling() {
    _offerPollTimer?.cancel();
    _offerPollTimer = Timer.periodic(const Duration(seconds: 15), (_) => _pollNewOffers());
  }

  Future<void> _pollNewOffers() async {
    if (!mounted || WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
    try {
      final latest = await WorkerApi.getJobOffers();
      if (!mounted) return;
      final incoming = latest.where((offer) =>
          offer.currentStatus == WorkerOffer.pending && !_knownOfferIds.contains(offer.id)).toList();
      _knownOfferIds.addAll(
        latest.where((offer) => offer.currentStatus != WorkerOffer.pending).map((offer) => offer.id),
      );
      setState(() {
        _replaceOffers(latest);
        _offersError = null;
      });
      if (incoming.isNotEmpty && !_incomingOfferDialogOpen && ModalRoute.of(context)?.isCurrent == true) {
        _knownOfferIds.add(incoming.first.id);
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
    Timer? ringTimer;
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
    ringTimer = Timer.periodic(const Duration(seconds: 2), (_) => ring());
    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            countdownTimer ??= Timer.periodic(const Duration(seconds: 1), (_) {
                if (!dialogContext.mounted || ModalRoute.of(dialogContext)?.isCurrent != true) return;
              setDialogState(() => now = DateTime.now());
              final expiry = (offer.expiresAt ?? offer.scheduledAt)?.toLocal();
                if (!responding && expiry != null && !expiry.isAfter(DateTime.now())) {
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
                if (accept) {
                  await WorkerApi.acceptOffer(offer.id);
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
                  await _refresh();
              if (accept && mounted) _openAccepted(offer);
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
                  Expanded(child: Text(t('New service request', 'नई सेवा रिक्वेस्ट'), style: WorkerLook.heading)),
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
                        Wrap(spacing: 8, runSpacing: 6, children: [
                          WorkerTag(offer.workerPayout == null ? t('Payout pending', 'कमाई तय नहीं')
                              : '₹${offer.workerPayout!.toStringAsFixed(2)}', icon: Icons.account_balance_wallet_outlined),
                          WorkerTag(countdownLabel(), icon: Icons.timer_outlined, color: WorkerLook.amber),
                        ]),
                        const SizedBox(height: 8),
                        if (offer.scheduledAt != null)
                          WorkerInfo(Icons.schedule_rounded, _dateLabel(offer.scheduledAt)),
                        if (offer.customerName?.trim().isNotEmpty == true)
                          WorkerInfo(Icons.person_outline_rounded, offer.customerName!),
                        if ((offer.customerReputation['customer_rating_count'] as num? ?? 0) > 0) ...[
                          WorkerInfo(Icons.star_outline_rounded,
                            "${offer.customerReputation['customer_rating_average']}/5 (${offer.customerReputation['customer_rating_count']})"),
                          ...((offer.customerReputation['customer_rating_comments'] as List? ?? []).take(2).map((comment) => Text('“${comment.toString()}”', style: const TextStyle(fontSize: 12, fontStyle: FontStyle.italic)))),
                        ],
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
                        if (offer.bookingNotes?.trim().isNotEmpty == true)
                          Padding(padding: const EdgeInsets.only(top: 6), child: Text(AirwayText.tr('Customer message: ${offer.bookingNotes}', 'ग्राहक का संदेश: ${offer.bookingNotes}'), style: const TextStyle(fontSize: 12, height: 1.35))),
                        if (offer.quantity > 1)
                          WorkerInfo(Icons.format_list_numbered_rounded, '${t('Quantity', 'मात्रा')} · ${offer.quantity}'),
                        if (offer.serviceMaterialRequirements.isNotEmpty)
                          WorkerInfo(Icons.home_repair_service_outlined, offer.serviceMaterialRequirements.join(', ')),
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
                    child: Text(AirwayText.tr('Reject', 'अस्वीकार करें')),
                  ),
                  FilledButton(
                    onPressed: responding || expired || !offer.canAccept || offer.workerPayout == null
                        ? null : () => respond(true),
                    child: responding
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : Text(offer.workerPayout == null
                            ? AirwayText.tr('Payout not set', 'कमाई तय नहीं')
                          : t('Accept', 'स्वीकार करें')),
                  ),
                ],
              ),
            );
          },
        ),
      );
    } finally {
      ringTimer?.cancel();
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
    if (mounted) {
      setState(() {
        if (showLoader) _loading = true;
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
      WorkerApi.getAssignedJobs,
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
      if (!mounted) return;

      setState(() {
        _profile = profile;
        if (results[0] != null) _replaceOffers(results[0] as List<WorkerOffer>);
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
        _offersError = offersError;
        _jobsError = jobsError;
        _earningsError = earningsError;
        _missionWalletError = missionWalletError;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error.toString().replaceFirst('Exception: ', '');
        });
      }
    } finally {
      if (mounted && showLoader) setState(() => _loading = false);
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
            upiId: _profile!.upiId,
            isOnline: actual,
            ratingAvg: _profile!.ratingAvg,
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
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => WorkerProfileEditScreen(profile: _profile!)),
    );
    if (changed == true) await _refresh();
  }

  Future<void> _editAccountProfile() async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const AccountProfileScreen(workerMode: true)),
    );
    if (changed == true) await _refresh();
  }

  Future<void> _openNotificationPreferences() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => const NotificationPreferencesScreen()),
    );
  }

  Future<void> _manageServices() async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => WorkerServiceManagementScreen(profile: _profile!)),
    );
    if (changed == true) await _refresh();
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
    final offer = await Navigator.of(context).push<WorkerOffer>(
      MaterialPageRoute(builder: (_) => JobOffersScreen(focusOfferId: focusOfferId)),
    );
    if (!mounted) return;
    await _refresh();
    if (mounted && offer != null) _openAccepted(offer);
  }

  void _openAccepted(WorkerOffer offer) {
    if (_jobsError != null) {
      _showJobs();
      return;
    }
    for (final job in _assignedJobs) {
      if (job['booking_id']?.toString() != offer.bookingId.toString()) continue;
      final id = int.tryParse(job['id']?.toString() ?? '');
      if (id != null) {
        _openAssignedJobs(assignmentId: id);
        return;
      }
    }
    _showJobs();
  }

  void _showJobs() => setState(() {
    _selectedTab = 1;
    _showHistory = false;
  });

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
      return const WorkerPage(body: Center(child: CircularProgressIndicator()));
    }

    if (_error != null) {
      return WorkerPage(
        appBar: AppBar(title: Text(AirwayText.tr('Worker Dashboard', 'वर्कर डैशबोर्ड'))),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.cloud_off_rounded, size: 48, color: AirwayColors.error),
                const SizedBox(height: 14),
                Text(_error!, textAlign: TextAlign.center),
                const SizedBox(height: 18),
                FilledButton.icon(
                  onPressed: () => _loadDashboard(),
                  icon: const Icon(Icons.refresh),
                  label: Text(AirwayText.tr('Try again', 'फिर कोशिश करें')),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final profile = _profile!;
    final photo = _photoUrl(profile);
    final name = profile.name?.trim() ?? '';
    final tabs = _tabTitles;
    return WorkerPage(
      appBar: AppBar(
        title: _selectedTab == 0
            ? Row(children: [
                InkWell(
                  borderRadius: BorderRadius.circular(22),
                  onTap: () => setState(() => _selectedTab = 3),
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
          const NotificationBellButton(),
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
        selectedIndex: _selectedTab,
        onDestinationSelected: (index) => setState(() => _selectedTab = index),
        destinations: [
          NavigationDestination(icon: const Icon(Icons.home_outlined), selectedIcon: const Icon(Icons.home_rounded), label: tabs[0]),
          NavigationDestination(icon: const Icon(Icons.work_outline_rounded), selectedIcon: const Icon(Icons.work_rounded), label: tabs[1]),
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
    key: PageStorageKey<String>('worker-$_selectedTab-${_selectedTab == 1 && _showHistory}'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: children,
      );

  List<WorkerOffer> get _waiting {
    final offers = _offers.where((o) => o.currentStatus == WorkerOffer.pending).toList();
    int deadline(WorkerOffer o) => (o.expiresAt ?? o.scheduledAt)?.millisecondsSinceEpoch ?? 8640000000000000;
    return offers..sort((a, b) => deadline(a).compareTo(deadline(b)));
  }

  bool _isClosed(Map<String, dynamic> job) =>
      const {'completed', 'cancelled', 'expired', 'rejected'}.contains(job['status']?.toString());

  bool _needsStart(Map<String, dynamic> job) => job['arrived_at'] != null &&
      (job['status'] == 'assigned' || job['status'] == 'confirmed');

  DateTime? _scheduled(Map<String, dynamic> job) =>
      DateTime.tryParse(job['scheduled_at']?.toString() ?? '')?.toLocal();

  List<Map<String, dynamic>> get _activeWork {
    final jobs = _assignedJobs.where((j) => !_isClosed(j)).toList();
    int time(Map<String, dynamic> j) => _scheduled(j)?.millisecondsSinceEpoch ?? 8640000000000000;
    return jobs..sort((a, b) => time(a).compareTo(time(b)));
  }

  Widget _buildHomeTab(WorkerProfile profile) {
    final t = AirwayText.tr;
    final pending = _waiting;
    final now = DateTime.now();
    final working = <Map<String, dynamic>>[];
    final today = <Map<String, dynamic>>[];
    final later = <Map<String, dynamic>>[];
    final earlier = <Map<String, dynamic>>[];
    var todayCount = 0;
    for (final job in _activeWork) {
      final start = _scheduled(job);
      final isToday = DateUtils.isSameDay(start, now);
      if (isToday) todayCount++;
      if (job['status'] == 'in_progress' || _needsStart(job)) {
        working.add(job);
      } else if (isToday) {
        today.add(job);
      } else if (start != null && start.isAfter(now)) {
        later.add(job);
      } else {
        earlier.add(job);
      }
    }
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
      if (_jobsError == null) ...[
        if (today.isNotEmpty || working.isEmpty) ...[
          _sectionHeading(t("Today's work", 'आज का काम'), action: t('All jobs', 'सभी काम'), onAction: _showJobs),
          if (today.isEmpty)
            _EmptyCard(
              icon: Icons.event_available_outlined, title: t('No jobs scheduled today', 'आज कोई काम तय नहीं है'),
              subtitle: profile.isOnline
                  ? t('New requests will appear here.', 'नई रिक्वेस्ट यहाँ दिखेंगी।')
                  : t('Go online to receive requests.', 'रिक्वेस्ट पाने के लिए ऑनलाइन हों।'),
            )
          else
            ...today.map(_buildJobPreview),
        ],
        if (earlier.isNotEmpty) ...[
          _sectionHeading(t('Still open', 'अधूरे काम'), action: t('View all', 'सभी देखें'), onAction: _showJobs),
          ...earlier.take(2).map(_buildJobPreview),
        ],
        if (later.isNotEmpty) ...[
          _sectionHeading(t('Coming up', 'आने वाले काम'), action: t('All jobs', 'सभी काम'), onAction: _showJobs),
          ...later.take(2).map(_buildJobPreview),
        ],
      ],
    ]);
  }

  Widget _buildJobsTab() {
    final t = AirwayText.tr;
    final active = _activeWork;
    final history = _assignedJobs.where(_isClosed).toList();
    final jobs = _showHistory ? history : active;
    final pending = _waiting;
    return _page([
      Card(child: ListTile(
        leading: const WorkerIcon(Icons.inbox_outlined),
        title: Text(t('Service requests', 'सर्विस रिक्वेस्ट')),
        subtitle: Text(_offersError != null ? t('Tap to refresh', 'अपडेट करने के लिए टैप करें')
            : t('${pending.length} waiting for you', '${pending.length} आपके जवाब का इंतज़ार कर रही हैं')),
        trailing: const Icon(Icons.chevron_right_rounded), onTap: _openOffers,
      )),
      Wrap(spacing: 8, children: [
        ChoiceChip(
          label: Text('${t('Active', 'चालू')} (${active.length})'),
          selected: !_showHistory, showCheckmark: false, onSelected: (_) => _showJobs(),
        ),
        ChoiceChip(
          label: Text('${t('History', 'इतिहास')} (${history.length})'),
          selected: _showHistory, showCheckmark: false,
          onSelected: (_) => setState(() => _showHistory = true),
        ),
      ]),
      const SizedBox(height: 8),
      if (_jobsError != null)
        _SectionErrorCard(message: _jobsError!, onRetry: _refresh)
      else if (jobs.isEmpty)
        _EmptyCard(
          icon: Icons.work_outline_rounded,
          title: _showHistory ? t('No past jobs', 'कोई पुराना काम नहीं') : t('No active jobs', 'कोई चालू काम नहीं'),
          subtitle: _showHistory
              ? t('Closed jobs will appear here.', 'बंद काम यहाँ दिखेंगे।')
              : t('Accepted jobs will appear here.', 'स्वीकार किए गए काम यहाँ दिखेंगे।'),
        )
      else
        ...jobs.map(_buildJobPreview),
    ]);
  }

  Future<void> _loadMoreEarnings() async {
    if (_earningsHistoryLoadingMore || _earningsNextOffset == null) return;
    setState(() => _earningsHistoryLoadingMore = true);
    try {
      final page = await WorkerApi.getEarnings(offset: _earningsNextOffset!);
      if (!mounted) return;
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
          SnackBar(content: Text('Could not load older earning history: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _earningsHistoryLoadingMore = false);
    }
  }

  Future<void> _requestEarningsWithdrawal() async {
    final available = double.tryParse('${_earningsSummary['available'] ?? '0'}') ?? 0;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Request earnings withdrawal?'),
        content: Text(
          'AIRway will reserve your full available job-earnings balance of ₹${available.toStringAsFixed(2)} immediately. You will not be able to submit another request until Admin pays and manually unlocks your account.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Request full amount'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _earningsWithdrawalSubmitting = true);
    try {
      final result = await WorkerApi.requestEarningsWithdrawal();
      if (!mounted) return;
      final amount = (result['withdrawal'] as Map?)?['amount']?.toString() ?? available.toStringAsFixed(2);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Withdrawal request for ₹$amount submitted. Amount reserved from your available balance.')),
      );
      await _refresh();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not submit withdrawal request: $error')),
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
      if (!mounted) return;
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
    final balance = double.tryParse('${_missionWallet!['balance'] ?? '0'}') ?? 0;
    if (balance <= 0) return;
    if (_profile?.upiId?.trim().isNotEmpty != true) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Add your UPI ID in Profile settings first.', 'पहले प्रोफ़ाइल सेटिंग में UPI ID जोड़ें।'))),
      );
      _editProfile();
      return;
    }
    _missionWithdrawalRequestKey ??= DateTime.now().microsecondsSinceEpoch.toString();
    _missionWithdrawalAmount ??= balance.toStringAsFixed(2);
    setState(() => _missionWithdrawalSaving = true);
    try {
      await WorkerApi.requestMissionWithdrawal(
        _missionWithdrawalAmount!,
        idempotencyKey: _missionWithdrawalRequestKey!,
      );
      _missionWithdrawalRequestKey = null;
      _missionWithdrawalAmount = null;
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Withdrawal request sent to AIRway for review.', 'निकासी अनुरोध AIRway को भेज दिया गया है।'))),
      );
      await _refresh();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AirwayText.tr('Could not request withdrawal: $error', 'निकासी अनुरोध नहीं भेज सके: $error'))),
        );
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
      return const _EmptyCard(icon: Icons.emoji_events_outlined, title: 'Mission rewards are loading', subtitle: 'Refresh to see your reward progress.');
    }
    final jobs = int.tryParse('${data['monthly_eligible_jobs_count'] ?? 0}') ?? 0;
    final balance = double.tryParse('${data['balance'] ?? 0}') ?? 0;
    final totalEarned = double.tryParse('${data['total_earned'] ?? 0}') ?? 0;
    final totalWithdrawn = double.tryParse('${data['total_withdrawn'] ?? 0}') ?? 0;
    final milestones = (data['milestones'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    final withdrawals = (data['withdrawals'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    final transactions = (data['transactions'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    final hasUpi = _profile?.upiId?.trim().isNotEmpty == true;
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
          Row(children: [
            const Icon(Icons.emoji_events_rounded, color: Color(0xFF315C46)),
            const SizedBox(width: 8),
            Expanded(child: Text(AirwayText.tr('Worker rewards wallet', 'वर्कर रिवॉर्ड वॉलेट'),
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700))),
          ]),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(15),
            decoration: BoxDecoration(
              color: const Color(0xFFEAF1EA),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(AirwayText.tr('Withdrawable reward balance', 'निकालने योग्य रिवॉर्ड बैलेंस'),
                  style: TextStyle(color: WorkerLook.muted, fontSize: 12)),
              const SizedBox(height: 3),
              Text('₹${balance.toStringAsFixed(2)}',
                  style: const TextStyle(fontSize: 27, fontWeight: FontWeight.w700, color: Color(0xFF315C46))),
              Text(AirwayText.tr('Total rewards earned: ₹${totalEarned.toStringAsFixed(2)}', 'कुल रिवॉर्ड कमाई: ₹${totalEarned.toStringAsFixed(2)}'),
                  style: TextStyle(color: WorkerLook.muted, fontSize: 11)),
              Text(AirwayText.tr('Total withdrawn: ₹${totalWithdrawn.toStringAsFixed(2)}', 'कुल निकासी: ₹${totalWithdrawn.toStringAsFixed(2)}'),
                  style: TextStyle(color: WorkerLook.muted, fontSize: 11)),
            ]),
          ),
          const SizedBox(height: 10),
          Text(AirwayText.tr('${data['mission_month'] ?? ''} · ${jobs} eligible services completed', '${data['mission_month'] ?? ''} · ${jobs} योग्य सेवाएँ पूरी कीं'),
              style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 5),
          for (final milestone in milestones)
            Builder(builder: (_) {
              final threshold = int.tryParse('${milestone['jobs']}') ?? 0;
              final reward = double.tryParse('${milestone['reward']}') ?? 0;
              final reached = milestone['achieved'] == true;
              return ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(reached ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                    color: reached ? AirwayColors.success : WorkerLook.muted),
                title: Text(AirwayText.tr('$threshold completed jobs', '$threshold पूरे किए गए काम'),
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text(AirwayText.tr('₹${reward.toStringAsFixed(0)} extra reward', '₹${reward.toStringAsFixed(0)} अतिरिक्त रिवॉर्ड')),
                trailing: Text(reached ? AirwayText.tr('Earned', 'मिल गया') : AirwayText.tr('Pending', 'बाकी'),
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700,
                        color: reached ? AirwayColors.success : WorkerLook.muted)),
              );
            }),
          const SizedBox(height: 5),
          Text(AirwayText.tr('Only completed and OTP-verified services with an original service charge above ₹500 count. Discounts do not affect eligibility; cancelled, disputed or refunded bookings are excluded. Progress resets monthly; history stays available.', 'सिर्फ OTP से सत्यापित पूरी सेवाएँ जिनका मूल सर्विस चार्ज ₹500 से अधिक है, गिनी जाएँगी। डिस्काउंट से पात्रता नहीं बदलेगी; रद्द, विवादित या रिफंड बुकिंग शामिल नहीं होंगी। प्रगति हर महीने रीसेट होगी; इतिहास सुरक्षित रहेगा।'),
              style: TextStyle(color: WorkerLook.muted, fontSize: 11, height: 1.4)),
          const Divider(height: 24),
          Text(AirwayText.tr('Invite another worker', 'दूसरे वर्कर को आमंत्रित करें'),
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          const SizedBox(height: 5),
          Text(AirwayText.tr('Share your code. When the invited worker is admin-approved and completes 5 eligible services above ₹500, you earn a withdrawable reward.', 'अपना कोड शेयर करें। आमंत्रित वर्कर के एडमिन से स्वीकृत होने और ₹500 से अधिक की 5 योग्य सेवाएँ पूरी करने पर आपको निकासी योग्य रिवॉर्ड मिलेगा।'),
              style: TextStyle(color: WorkerLook.muted, fontSize: 11, height: 1.4)),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(color: const Color(0xFFF7F5F0), borderRadius: BorderRadius.circular(12)),
            child: Row(children: [
              Expanded(child: Text(referralCode, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, letterSpacing: 1.2))),
              IconButton(
                tooltip: 'Copy referral code',
                onPressed: referralCode.isEmpty ? null : () async {
                  await Clipboard.setData(ClipboardData(text: referralCode));
                  if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Worker referral code copied.')));
                },
                icon: const Icon(Icons.copy_rounded),
              ),
            ]),
          ),
          const SizedBox(height: 5),
          Text(
            data['worker_referral_active'] == false
                ? 'Worker referral rewards are temporarily paused.'
                : 'Reward per successful referral: ₹${referralReward.toStringAsFixed(0)}',
            style: const TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF315C46)),
          ),
          if (workerReferrals.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('No worker referrals yet.', style: TextStyle(color: WorkerLook.muted, fontSize: 12)),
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
          const SizedBox(height: 12),
          if (!hasUpi)
            TextButton.icon(
              onPressed: _editProfile,
              icon: const Icon(Icons.account_balance_outlined),
              label: Text(AirwayText.tr('Add UPI ID to withdraw', 'निकासी के लिए UPI ID जोड़ें')),
            )
          else
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: balance > 0 && !_missionWithdrawalSaving ? _withdrawMissionRewards : null,
                icon: _missionWithdrawalSaving
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.payments_outlined),
                label: Text(AirwayText.tr('Withdraw reward balance', 'रिवॉर्ड बैलेंस निकालें')),
              ),
            ),
          if (transactions.isNotEmpty) ...[
            const Divider(height: 22),
            Text(AirwayText.tr('Reward transaction history', 'रिवॉर्ड लेन-देन का इतिहास'),
                style: const TextStyle(fontWeight: FontWeight.w700)),
            for (final item in transactions)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(item['type_display']?.toString() ?? item['type']?.toString() ?? 'Reward'),
                subtitle: Text(
                  '${item['description'] ?? ''}\nRef: ${item['reference_key'] ?? '—'}',
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: (double.tryParse('${item['amount'] ?? '0'}') ?? 0) > 0
                    ? Text(
                        '${item['type'] == 'withdrawal' ? '-' : '+'}₹${double.tryParse('${item['amount']}')?.toStringAsFixed(2) ?? item['amount']}',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      )
                    : null,
              ),
          ],
          if (withdrawals.isNotEmpty) ...[
            const Divider(height: 22),
            Text(AirwayText.tr('Withdrawal requests', 'निकासी अनुरोध'),
                style: const TextStyle(fontWeight: FontWeight.w700)),
            for (final withdrawal in withdrawals)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text('₹${withdrawal['amount'] ?? '0'}'),
                subtitle: Text(withdrawal['payout_upi_id']?.toString() ?? ''),
                trailing: Text(withdrawal['status']?.toString().toUpperCase() ?? 'PENDING',
                    style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700)),
              ),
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

  Widget _buildEarningsTab() {
    double summaryTotal(String key) =>
        double.tryParse('${_earningsSummary[key] ?? '0'}') ?? 0;
    final earned = summaryTotal('earned');
    final available = summaryTotal('available');
    final reserved = summaryTotal('reserved');
    final pending = summaryTotal('pending');
    final onHold = summaryTotal('on_hold_gross');
    final paid = summaryTotal('paid');
    final codDue = summaryTotal('cod_remittance_due');
    final codAdjusted = summaryTotal('cod_remittance_adjusted');
    final codRemitted = summaryTotal('cod_cash_remitted');
    final withdrawalLocked = _withdrawalSummary['locked'] == true;
    final canRequestWithdrawal = _withdrawalSummary['can_request'] == true;
    final latestWithdrawal = _withdrawalSummary['latest_request'] is Map
        ? Map<String, dynamic>.from(_withdrawalSummary['latest_request'] as Map)
        : null;
    String money(double value) => NumberFormat.currency(
      locale: 'en_IN', symbol: '₹', decimalDigits: 2,
    ).format(value);

    final t = AirwayText.tr;
    final rewards = Card(child: ExpansionTile(
      key: const PageStorageKey('worker-missions'),
      leading: const WorkerIcon(Icons.emoji_events_outlined),
      title: Text(t('Rewards & missions', 'रिवॉर्ड और मिशन')),
      subtitle: Text(t('View your separate rewards wallet', 'अपना अलग रिवॉर्ड वॉलेट देखें')),
      children: [_buildMissionRewardsCard()],
    ));
    if (_earningsError != null) {
      return _page([_SectionErrorCard(message: _earningsError!, onRetry: _refresh), rewards]);
    }
    return _page([
      Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [Color(0xFF315C46), Color(0xFF214735)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              AirwayText.tr('Available for payout', 'भुगतान के लिए उपलब्ध'),
              style: const TextStyle(color: Colors.white70, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 7),
            Text(
              money(available),
              style: const TextStyle(color: Colors.white, fontSize: 26, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 5),
            Text(
              AirwayText.tr('Only settled and approved earnings are included', 'केवल सेटल और स्वीकृत कमाई शामिल है'),
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
          ],
        ),
      ),
      const SizedBox(height: 10),
      _earningSummaryCard(t('Total earned', 'कुल कमाई'), earned, Icons.trending_up_rounded, WorkerLook.green),
      if (codDue > 0 || codAdjusted > 0 || codRemitted > 0) ...[
        const SizedBox(height: 10),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0xFFFFFBF4),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: const Color(0xFFF0DFC3)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                AirwayText.tr('COD cash settlement', 'COD नकद सेटलमेंट'),
                style: const TextStyle(fontWeight: FontWeight.w700, color: AirwayColors.text),
              ),
              const SizedBox(height: 9),
              WorkerAmounts(t('Outstanding COD due', 'बाकी COD बकाया'), money(codDue)),
              const SizedBox(height: 6),
              WorkerAmounts(t('Adjusted from future earnings', 'आने वाली कमाई से एडजस्ट'), money(codAdjusted)),
              const SizedBox(height: 6),
              WorkerAmounts(t('Cash remitted to AIRway', 'AIRway को जमा नकद'), money(codRemitted)),
              if (codDue > 0) ...[
                const SizedBox(height: 8),
                Text(
                  AirwayText.tr(
                    'This due will be adjusted automatically from your future eligible earnings. Withdrawal unlocks after it is cleared.',
                    'यह बकाया आपकी आने वाली योग्य कमाई से अपने-आप एडजस्ट होगा। इसके क्लियर होने के बाद निकासी खुलेगी।',
                  ),
                  style: TextStyle(color: WorkerLook.muted, fontSize: 11, height: 1.35),
                ),
              ],
            ],
          ),
        ),
      ],
      if (reserved > 0) ...[
        const SizedBox(height: 10),
        _earningSummaryCard(t('Pending withdrawal', 'निकासी बाकी'), reserved, Icons.lock_clock_outlined, WorkerLook.amber),
      ],
      const SizedBox(height: 10),
      if (canRequestWithdrawal)
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: _earningsWithdrawalSubmitting ? null : _requestEarningsWithdrawal,
            icon: _earningsWithdrawalSubmitting
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.account_balance_wallet_outlined),
            label: Text(_earningsWithdrawalSubmitting
                ? t('Submitting…', 'भेज रहे हैं…') : t('Withdraw available balance', 'उपलब्ध राशि निकालें')),
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
          ),
        )
      else
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            color: withdrawalLocked ? const Color(0xFFFFF7ED) : const Color(0xFFF3F7F3),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: withdrawalLocked ? const Color(0xFFF4D3AE) : const Color(0xFFEAE6DE)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(withdrawalLocked ? Icons.lock_outline_rounded : Icons.info_outline_rounded,
                  color: withdrawalLocked ? const Color(0xFFB45309) : AirwayColors.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  withdrawalLocked
                      ? (codDue > 0
                          ? AirwayText.tr(
                              '₹${money(codDue)} COD cash is due to AIRway. It will be adjusted from future eligible earnings before withdrawal unlocks.',
                              '₹${money(codDue)} COD नकद AIRway को देना बाकी है। निकासी खुलने से पहले यह आने वाली योग्य कमाई से एडजस्ट होगा।',
                            )
                          : 'Withdrawal is locked. AIRway Admin will update your request after manual payment and unlock your account when ready.')
                      : 'Withdrawal unlocks when your available job earnings reach ₹500. You can then request the full available balance.',
                  style: TextStyle(color: WorkerLook.muted, fontSize: 12, height: 1.35),
                ),
              ),
            ],
          ),
        ),
      if (latestWithdrawal != null) ...[
        const SizedBox(height: 10),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            color: const Color(0xFFF3F7F3),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFFEAE6DE)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Latest withdrawal #${latestWithdrawal['id']}', style: const TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              Text('₹${latestWithdrawal['amount'] ?? '0.00'} • ${(latestWithdrawal['status'] ?? 'pending').toString().toUpperCase()}',
                  style: TextStyle(color: WorkerLook.muted, fontSize: 12)),
              if ((latestWithdrawal['payout_reference']?.toString() ?? '').isNotEmpty)
                Text('UTR: ${latestWithdrawal['payout_reference']}', style: TextStyle(color: WorkerLook.muted, fontSize: 12)),
              if ((latestWithdrawal['admin_note']?.toString() ?? '').isNotEmpty)
                Text('Admin note: ${latestWithdrawal['admin_note']}', style: TextStyle(color: WorkerLook.muted, fontSize: 12)),
            ],
          ),
        ),
      ],
      const SizedBox(height: 12),
      _earningSummaryCard(t('Pending', 'लंबित'), pending, Icons.hourglass_top_rounded, WorkerLook.amber),
      const SizedBox(height: 8),
      _earningSummaryCard(t('Gross on hold', 'रोकी गई कुल राशि'), onHold, Icons.pause_circle_outline_rounded, WorkerLook.amber),
      const SizedBox(height: 10),
      _earningSummaryCard(AirwayText.tr('Already received', 'पहले से प्राप्त'), paid, Icons.check_circle_outline_rounded, AirwayColors.success),
      const SizedBox(height: 10),
      Container(
        padding: const EdgeInsets.all(13),
        decoration: BoxDecoration(
          color: const Color(0xFFF3F7F3),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFFEAE6DE)),
        ),
        child: Row(children: [
          const Icon(Icons.account_balance_outlined, color: Color(0xFF315C46)),
          const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(t('Payout account', 'भुगतान खाता'), style: WorkerLook.title),
            Text(
              _profile?.upiId?.trim().isNotEmpty == true
                  ? _profile!.upiId!
                  : t('Add your UPI ID in Profile settings', 'प्रोफ़ाइल में अपनी UPI ID जोड़ें'),
              style: TextStyle(color: WorkerLook.muted, fontSize: 12),
            ),
          ])),
          TextButton(onPressed: _editProfile, child: Text(t('Edit', 'बदलें'))),
        ]),
      ),
      const SizedBox(height: 10),
      rewards,
      const SizedBox(height: 12),
      Text(
        AirwayText.tr('Earning history', 'कमाई का इतिहास'),
        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
      ),
      const SizedBox(height: 8),
      if (_earnings.isEmpty)
        _EmptyCard(
          icon: Icons.account_balance_wallet_outlined,
          title: t('No settled earnings yet', 'अभी कोई सेटलमेंट नहीं हुआ'),
          subtitle: t('Verified earnings appear after payment settles.', 'भुगतान पूरा होने के बाद कमाई यहाँ दिखेगी।'),
        )
      else
        ..._earnings.map(_buildEarningRow),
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
      Text(
        'Commission and payout status are controlled by AIRway finance. Amounts on hold are not available for withdrawal.',
        style: TextStyle(color: WorkerLook.muted, fontSize: 12),
      ),
    ]);
  }

  Widget _earningSummaryCard(String title, double amount, IconData icon, Color accent) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 13, horizontal: 14),
      decoration: const ShapeDecoration(color: Colors.white, shape: WorkerLook.outline),
      child: Row(children: [
        Icon(icon, color: accent, size: 20),
        const SizedBox(width: 10),
        Expanded(child: WorkerAmounts(title,
          NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 2).format(amount))),
      ]),
    );
  }

  Widget _buildProfileTab(WorkerProfile profile) {
    final hi = AirwayLocale.current.languageCode == 'hi';
    final t = AirwayText.tr;
    final photo = _photoUrl(profile);
    final services = profile.serviceItems;
    return _page([
      Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(children: [
            CircleAvatar(
              radius: 27, backgroundColor: WorkerLook.soft,
              foregroundImage: photo == null ? null : NetworkImage(photo),
              onForegroundImageError: photo == null ? null : (_, __) {},
              child: const Icon(Icons.person_rounded, size: 28, color: WorkerLook.green),
            ),
            const SizedBox(width: 14),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(profile.name?.trim().isNotEmpty == true ? profile.name! : t('AIRway Worker', 'AIRway वर्कर'),
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
              Text(profile.phone ?? t('Phone not available', 'फ़ोन उपलब्ध नहीं'), style: TextStyle(color: WorkerLook.muted)),
              const SizedBox(height: 5),
              WorkerTag(t('Verified worker', 'सत्यापित वर्कर'), icon: Icons.verified_rounded),
            ])),
            IconButton(tooltip: t('Edit profile', 'प्रोफ़ाइल संपादित करें'), onPressed: _editProfile, icon: const Icon(Icons.edit_outlined)),
          ]),
        ),
      ),
      _sectionHeading(t('Work settings', 'काम की सेटिंग')),
      Card(
        child: Column(children: [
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
                subtitle: item['capabilities'] is List && (item['capabilities'] as List).isNotEmpty
                    ? Text((item['capabilities'] as List).join(', '), maxLines: 2, overflow: TextOverflow.ellipsis)
                    : null,
              )).toList(),
            ),
        ]),
      ),
      Card(
        child: Column(children: [
          ListTile(
            leading: const Icon(Icons.schedule_outlined),
            title: Text(hi ? 'कार्य समय' : 'Working hours'),
            subtitle: Text(hi ? 'साप्ताहिक उपलब्धता अपडेट करें' : 'Update your weekly availability'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () async {
              await Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const WorkerAvailabilitySettingsScreen()),
              );
              if (mounted) await _refresh();
            },
          ),
          const Divider(height: 1),
          ListTile(leading: const Icon(Icons.account_balance_wallet_outlined), title: Text(hi ? 'कमाई और भुगतान' : 'Earnings & payouts'), subtitle: Text(hi ? 'कमाई टैब में दर्ज कमाई देखें' : 'View credited job earnings in the Earnings tab'), trailing: const Icon(Icons.chevron_right_rounded), onTap: () => setState(() => _selectedTab = 2)),
          const Divider(height: 1),
          ListTile(leading: const Icon(Icons.notifications_active_outlined), title: Text(hi ? 'जॉब अलर्ट' : 'Job alerts'), subtitle: Text(hi ? 'नई सर्विस ऑफ़र जॉब्स टैब में दिखेंगे' : 'New service offers appear in the Jobs tab'), trailing: const Icon(Icons.chevron_right_rounded), onTap: _openOffers),
        ]),
      ),
      Card(
        child: ListTile(
          leading: const Icon(Icons.event_busy_outlined, color: AirwayColors.primary),
          title: Text(t('Leave management', 'छुट्टी प्रबंधन')),
          subtitle: Text(t('Request time off and track Admin decisions', 'छुट्टी का अनुरोध करें और एडमिन का निर्णय देखें')),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const WorkerLeaveScreen()),
          ),
        ),
      ),
      Card(child: ExpansionTile(
        key: const PageStorageKey('worker-details'),
        leading: const WorkerIcon(Icons.badge_outlined),
        title: Text(t('Work profile', 'वर्क प्रोफ़ाइल')),
        subtitle: Text(t('Rating, documents, service areas and UPI', 'रेटिंग, दस्तावेज़, सेवा क्षेत्र और UPI')),
        children: [
          _detailTile(Icons.star_outline_rounded, t('Rating', 'रेटिंग'), profile.ratingAvg == null ? t('Not rated yet', 'अभी रेटिंग नहीं') : profile.ratingAvg!.toStringAsFixed(1)),
          _detailTile(Icons.work_history_outlined, t('Experience', 'अनुभव'), t('${profile.experienceYears ?? 0} years', '${profile.experienceYears ?? 0} वर्ष')),
          _detailTile(Icons.school_outlined, t('Qualification', 'योग्यता'), profile.qualification?.isNotEmpty == true ? profile.qualification! : t('Not added', 'जोड़ा नहीं गया')),
          _detailTile(Icons.home_outlined, t('Residential address', 'निवास का पता'), profile.residentialAddress?.isNotEmpty == true ? profile.residentialAddress! : t('Not added', 'जोड़ा नहीं गया')),
          _detailTile(Icons.location_on_outlined, t('Landmark', 'पहचान स्थल'), profile.landmark?.isNotEmpty == true ? profile.landmark! : t('Not added', 'जोड़ा नहीं गया')),
          _detailTile(Icons.handyman_outlined, t('Tools / equipment', 'औज़ार / उपकरण'), profile.equipmentDetails?.isNotEmpty == true ? profile.equipmentDetails! : t('Not added', 'जोड़ा नहीं गया')),
          _detailTile(Icons.payments_outlined, t('Payout UPI ID', 'भुगतान UPI ID'), profile.upiId?.isNotEmpty == true ? profile.upiId! : t('Not added', 'जोड़ा नहीं गया')),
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
          if (profile.zones.isNotEmpty) _detailTile(Icons.map_outlined, t('Service areas', 'सेवा क्षेत्र'), profile.zones.join(', ')),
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
            leading: const Icon(Icons.person_off_outlined),
            title: Text(hi ? 'खाता हटाने का अनुरोध' : 'Delete account'),
            subtitle: Text(hi ? 'अपना AIRway खाता बंद करने का अनुरोध भेजें' : 'Submit a request to close your AIRway account'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const AccountDeletionScreen()),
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
                onSecondaryAction: () => setState(() => _selectedTab = 2),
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
    ]);
  }

  Widget _overview(WorkerProfile profile, int requests, int today) {
    final t = AirwayText.tr;
    final online = profile.isOnline;
    final available = double.tryParse(_earningsSummary['available']?.toString() ?? '');
    final payout = available == null || _earningsError != null ? '—'
        : NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 2).format(available);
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
          duration: const Duration(milliseconds: 220),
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
              Text(online ? t('Ready for new requests', 'नई रिक्वेस्ट के लिए उपलब्ध')
                  : t('Go online to receive requests', 'रिक्वेस्ट पाने के लिए ऑनलाइन हों'),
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
          metric(_jobsError == null ? '$today' : '—', t('Today', 'आज के काम'), _showJobs),
          const SizedBox(height: 26, child: VerticalDivider(width: 1)),
          metric(payout, t('Available', 'उपलब्ध राशि'), () => setState(() => _selectedTab = 2)),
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
      if (accept) {
        await WorkerApi.acceptOffer(offer.id);
      } else {
        await WorkerApi.declineOffer(offer.id);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(accept
            ? AirwayText.tr('Service accepted. Your job is confirmed.', 'सेवा स्वीकार हो गई। आपका काम कन्फ़र्म है।')
            : AirwayText.tr('Request rejected.', 'रिक्वेस्ट अस्वीकार कर दी गई।')),
      ));
      await _refresh();
      if (accept && mounted) _openAccepted(offer);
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
            badge: WorkerTag(payout == null ? t('Payout pending', 'कमाई तय नहीं') : '₹${payout.toStringAsFixed(2)}',
                color: payout == null ? WorkerLook.amber : WorkerLook.green),
          ),
          const SizedBox(height: 10),
          WorkerInfo(Icons.schedule_rounded, '$when · ${offer.expectedDurationMinutes} ${t('min', 'मिनट')}'),
          if (address.isNotEmpty) WorkerInfo(Icons.location_on_outlined, address, lines: 2),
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
            Row(children: [
              if (offer.canDecline) ...[
                Expanded(child: OutlinedButton(
                  onPressed: () => _respondToOfferFromHome(offer, accept: false),
                  child: Text(t('Decline', 'मना करें')),
                )),
                const SizedBox(width: 10),
              ],
              Expanded(flex: 2, child: FilledButton(
                onPressed: offer.canAccept && payout != null
                    ? () => _respondToOfferFromHome(offer, accept: true) : null,
                child: Text(t('Accept job', 'काम स्वीकार करें')),
              )),
            ]),
        ]),
      ),
    );
  }

  Widget _buildEarningRow(Map<String, dynamic> item) {
    final gross = double.tryParse('${item['gross_amount']}') ?? 0;
    final commission = double.tryParse('${item['commission_amount']}') ?? 0;
    final net = double.tryParse('${item['net_amount']}') ?? 0;
    final codRetained = double.tryParse('${item['cod_cash_retained_amount']}') ?? 0;
    final codOffset = double.tryParse('${item['cod_remittance_offset_amount']}') ?? 0;
    final codOriginalPayout = double.tryParse('${item['cod_original_worker_payout']}');
    final payoutReference = item['payout_reference']?.toString() ?? '';
    final status = item['status']?.toString() ?? 'pending';
    final statusLabel = switch (status) {
      'available' => item['settlement_batch_id'] != null ? 'In weekly settlement' : 'Available',
      'paid' => payoutReference.startsWith('COD-OFFSET-')
          ? AirwayText.tr('Adjusted against COD due', 'COD बकाये में एडजस्ट')
          : 'Paid',
      'reserved' => 'Withdrawal requested',
      'on_hold' => 'On hold',
      _ => 'Pending settlement',
    };
    final statusColor = switch (status) {
      'available' || 'paid' => AirwayColors.success,
      'reserved' || 'on_hold' => const Color(0xFFB45309),
      _ => const Color(0xFF8A641B),
    };
    final title = item['service_title']?.toString().trim();
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFEAE6DE)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(
            title?.isNotEmpty == true ? title! : 'Service earning',
            style: const TextStyle(fontWeight: FontWeight.w700, color: AirwayColors.text),
          )),
          Text(
            statusLabel,
            style: TextStyle(color: statusColor, fontSize: 11, fontWeight: FontWeight.w700),
          ),
        ]),
        const SizedBox(height: 5),
        Text(
          'Booking #${item['booking_id'] ?? '—'} • ${_dateLabel(item['available_at'] ?? item['created_at'])}',
          style: TextStyle(color: WorkerLook.muted, fontSize: 11),
        ),
        if (item['settlement_batch_id'] != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              'Weekly settlement #${item['settlement_batch_id']} • ${item['settlement_period_start']} to ${item['settlement_period_end']}',
              style: TextStyle(color: WorkerLook.muted, fontSize: 11),
            ),
          ),
        const Divider(height: 18),
        if (codOriginalPayout == null) ...[
          _earningAmountLine(
            item['extra_work_id'] != null ? 'Approved extra-work amount' : 'Service amount',
            gross,
          ),
          if (item['commission_amount'] != null)
            _earningAmountLine(
              item['commission_rate'] == null
                  ? 'AIRway price–payout difference'
                  : 'AIRway commission (${item['commission_rate']}%)',
              -commission,
            ),
        ] else
          _earningAmountLine(AirwayText.tr('Fixed worker payout', 'निश्चित वर्कर पेआउट'), codOriginalPayout),
        if (codRetained > 0)
          _earningAmountLine(AirwayText.tr('COD cash already received', 'COD नकद पहले ही मिला'), -codRetained),
        if (codOffset > 0)
          _earningAmountLine(AirwayText.tr('Adjusted against earlier COD due', 'पुराने COD बकाये में एडजस्ट'), -codOffset),
        if ((double.tryParse('${item['adjustment_amount'] ?? '0'}') ?? 0) != 0)
          _earningAmountLine(
            'Finance adjustment',
            double.tryParse('${item['adjustment_amount']}') ?? 0,
          ),
        const SizedBox(height: 5),
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text(
            codOriginalPayout != null || codRetained > 0 || codOffset > 0
                ? AirwayText.tr('Remaining payable', 'बाकी भुगतान')
                : 'Your earning',
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          Text(
            item['net_amount'] == null ? 'Awaiting rate' : '₹${net.toStringAsFixed(2)}',
            style: const TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF315C46), fontSize: 16),
          ),
        ]),
        if ((item['adjustment_note']?.toString() ?? '').isNotEmpty) ...[
          const SizedBox(height: 6),
          Text('Finance note: ${item['adjustment_note']}', style: TextStyle(color: WorkerLook.muted, fontSize: 11)),
        ],
        if ((item['hold_reason']?.toString() ?? '').isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(item['hold_reason'].toString(), style: const TextStyle(color: Color(0xFFB45309), fontSize: 12)),
        ],
        if ((item['earning_reference']?.toString() ?? '').isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Text('Earning reference: ${item['earning_reference']}', style: TextStyle(color: WorkerLook.muted, fontSize: 11)),
          ),
        if ((item['payment_reference']?.toString() ?? '').isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Text('Payment reference: ${item['payment_reference']}', style: TextStyle(color: WorkerLook.muted, fontSize: 11)),
          ),
        if ((item['payout_reference']?.toString() ?? '').isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Text('Payout reference: ${item['payout_reference']}', style: TextStyle(color: WorkerLook.muted, fontSize: 11)),
          ),
      ]),
    );
  }

  Widget _earningAmountLine(String label, double amount) {
    final prefix = amount < 0 ? '-₹' : '₹';
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: WorkerAmounts(label, '$prefix${amount.abs().toStringAsFixed(2)}'),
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
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            title: Text(job['service_title']?.toString() ?? t('Service job', 'सर्विस')),
            subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('#${job['booking_id'] ?? job['id']} · ${_dateLabel(job['scheduled_at'])}'),
              if (job['address']?.toString().trim().isNotEmpty == true && !_isClosed(job))
                Text(job['address'].toString(), maxLines: 1, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 6),
              WorkerTag(label, color: showStartOtp ? WorkerLook.amber
                  : _isClosed(job) ? WorkerLook.muted : WorkerLook.green),
            ]),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: assignmentId == null ? null : () => _openAssignedJobs(assignmentId: assignmentId),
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
    return DateFormat('dd MMM, hh:mm a').format(parsed.toLocal());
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
