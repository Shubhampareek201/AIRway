import 'package:airway/features/notification/data/push_notification_service.dart';
import 'dart:async';
import 'package:airway/core/network/platform_io.dart';
import 'offer_highlights.dart';
import 'job_schedule.dart';

import 'package:airway/features/worker/presentation/widgets/extra_service_sheet.dart';

import 'package:airway/features/worker/presentation/widgets/worker_start_otp.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FilteringTextInputFormatter;
import 'package:airway/features/worker/presentation/worker_ui.dart';
import 'package:airway/features/worker/presentation/worker_money.dart';
import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:geolocator/geolocator.dart';
import 'package:intl/intl.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/features/worker/data/worker_api.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/features/worker/data/worker_models.dart';
import 'package:airway/features/booking/data/booking_models.dart';
import 'package:airway/features/booking/data/booking_api.dart';
import 'package:airway/features/ratings/data/rating_api.dart';

class AssignedJobScreen extends StatefulWidget {
  const AssignedJobScreen({super.key, this.assignmentId});

  final int? assignmentId;

  @override
  State<AssignedJobScreen> createState() => _AssignedJobScreenState();
}

class _AssignedJobScreenState extends State<AssignedJobScreen> with WidgetsBindingObserver {
  WorkerAssignmentDetail? _jobDetail;
  final _jobClock = JobMinuteClock();
  List<Map<String, dynamic>> _jobDisputes = [];
  Future<Map<String, String>>? _photoHeaders;
  bool _loading = true;
  String? _error;
  bool _isActionInProgress = false;
  bool _hasRatedCustomer = false;
  bool _adminReviewPending = false;
  bool _cashStatusStale = false;
  int _detailVersion = 0;
  Timer? _locationTimer;
  StreamSubscription<Position>? _locationSubscription;
  Timer? _contactRefreshTimer;
  StreamSubscription<RemoteMessage>? _cashUpdates;
  int? _sharingAssignmentId;
  bool _locationPermissionBlocked = false;
  bool _locationSharingEnabled = false;
  bool _locationConsentRequestInProgress = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _jobClock.resume();
    _cashUpdates = PushNotificationService.messages.listen((message) {
      final job = _jobDetail;
      if (mounted && job != null && message.data['notification_kind'] == 'worker_visit_cancelled' &&
          message.data['assignment_id']?.toString() == job.assignmentId.toString()) {
        _clearClosedJob();
        return;
      }
      if (mounted && job != null && message.data['notification_kind'] == 'cash_review' &&
          message.data['assignment_id']?.toString() == job.assignmentId.toString()) {
        unawaited(_refreshContactAccess());
      }
    });
    _loadAssignedJob();
  }

  @override
  void dispose() {
    _jobClock.dispose();
    _locationTimer?.cancel();
    final id = _jobDetail?.assignmentId;
    if (_locationSharingEnabled && id != null) {
      WorkerApi.setJobLocationSharing(id, enabled: false).ignore();
    }
    _sharingAssignmentId = null;
    _locationSharingEnabled = false;
    _locationSubscription?.cancel();
    _contactRefreshTimer?.cancel();
    _cashUpdates?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _jobClock.pause();
      return;
    }
    _jobClock.resume();
    if (_jobDetail != null) {
      _locationPermissionBlocked = false;
      _configureLocationSharing(_jobDetail!);
      _refreshContactAccess();
    }
  }

  bool _canShareLocation(WorkerAssignmentDetail job) =>
      job.status == BookingStatus.assigned ||
      job.status == BookingStatus.inProgress;

  void _configureLocationSharing(WorkerAssignmentDetail job) {
    if (!mounted || _jobDetail?.assignmentId != job.assignmentId) return;
    if (!_canShareLocation(job)) _locationSharingEnabled = false;
    if (!_locationSharingEnabled) {
      _locationTimer?.cancel();
      _locationTimer = null;
      _sharingAssignmentId = null;
      unawaited(_stopLocationStream());
      return;
    }
    final visibilityStartsAt = job.scheduledAt.subtract(const Duration(minutes: 30));
    final now = DateTime.now();
    if (now.isBefore(visibilityStartsAt)) {
      _locationTimer?.cancel();
      _sharingAssignmentId = null;
      unawaited(_stopLocationStream());
      _locationTimer = Timer(
        visibilityStartsAt.difference(now),
        () => _configureLocationSharing(job),
      );
      return;
    }
    if (_sharingAssignmentId != job.assignmentId) {
      _locationTimer?.cancel();
      unawaited(_stopLocationStream());
      _sharingAssignmentId = job.assignmentId;
    }
    unawaited(_startBackgroundLocationStream(job.assignmentId));
  }

  Future<void> _setLocationSharing(bool enabled) async {
    final job = _jobDetail;
    if (job == null || _locationConsentRequestInProgress) return;
    setState(() {
      _locationConsentRequestInProgress = true;
      if (!enabled) _locationSharingEnabled = false;
    });
    if (!enabled) _configureLocationSharing(job);
    try {
      if (enabled && !await _ensureJobLocationPermission()) {
        if (mounted) setState(() => _locationConsentRequestInProgress = false);
        return;
      }
      if (!mounted) return;
      await WorkerApi.setJobLocationSharing(
        job.assignmentId,
        enabled: enabled,
      );
      if (!mounted || _jobDetail?.assignmentId != job.assignmentId) {
        if (enabled) {
          WorkerApi.setJobLocationSharing(job.assignmentId, enabled: false).ignore();
        }
        if (mounted) setState(() => _locationConsentRequestInProgress = false);
        return;
      }
      setState(() {
        _locationSharingEnabled = enabled;
        _locationConsentRequestInProgress = false;
        if (enabled) _locationPermissionBlocked = false;
      });
      _configureLocationSharing(_jobDetail!);
      _scheduleContactUnlock(_jobDetail!);
    } catch (e) {
      if (!mounted) return;
      setState(() => _locationConsentRequestInProgress = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr(
          'Could not update location-sharing permission: $e',
          'लोकेशन शेयरिंग अनुमति अपडेट नहीं हो सकी: $e',
        ))),
      );
    }
  }

  Future<bool> _ensureJobLocationPermission() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AirwayText.tr('Turn on device location to share your live route.', 'लाइव लोकेशन साझा करने के लिए डिवाइस की लोकेशन चालू करें।'))),
        );
      }
      return false;
    }
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      final settings = await FirebaseMessaging.instance.getNotificationSettings();
      if (settings.authorizationStatus != AuthorizationStatus.authorized) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(AirwayText.tr('Allow notifications for the live location indicator. You can work without sharing.', 'लाइव लोकेशन संकेत के लिए नोटिफ़िकेशन की अनुमति दें। बिना लोकेशन साझा किए भी काम कर सकते हैं।')),
            action: SnackBarAction(label: AirwayText.tr('Settings', 'सेटिंग्स'), onPressed: () {
              Geolocator.openAppSettings();
            }),
          ));
        }
        return false;
      }
    }
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (!_canUsePermission(permission)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(AirwayText.tr('Location access is off. You can still complete this job.', 'लोकेशन की अनुमति बंद है। फिर भी काम पूरा कर सकते हैं।')),
            action: SnackBarAction(label: AirwayText.tr('Settings', 'सेटिंग्स'), onPressed: () {
              Geolocator.openAppSettings();
            }),
          ),
        );
      }
      return false;
    }
    return true;
  }

  bool _canUsePermission(LocationPermission permission) =>
      permission == LocationPermission.always ||
      permission == LocationPermission.whileInUse;

  Future<void> _stopLocationStream() async {
    final subscription = _locationSubscription;
    _locationSubscription = null;
    await subscription?.cancel();
  }

  Future<void> _startBackgroundLocationStream(int assignmentId) async {
    if (_locationSubscription != null ||
        _locationPermissionBlocked ||
        _sharingAssignmentId != assignmentId) return;
    try {
      final permission = await Geolocator.checkPermission();
      if (!mounted || !_locationSharingEnabled ||
          _sharingAssignmentId != assignmentId || _locationSubscription != null ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
      if (!_canUsePermission(permission)) {
        _locationPermissionBlocked = true;
        return;
      }
      late final LocationSettings settings;
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        settings = AndroidSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 10,
          intervalDuration: const Duration(seconds: 15),
          foregroundNotificationConfig: const ForegroundNotificationConfig(
            notificationTitle: 'AIRway live location is active',
            notificationText: 'Your location is being shared with the customer for this active service.',
            notificationChannelName: 'AIRway service tracking',
            enableWakeLock: true,
            setOngoing: true,
          ),
        );
      } else if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
        settings = AppleSettings(
          accuracy: LocationAccuracy.best,
          activityType: ActivityType.automotiveNavigation,
          distanceFilter: 10,
          pauseLocationUpdatesAutomatically: false,
          showBackgroundLocationIndicator: true,
          allowBackgroundLocationUpdates: true,
        );
      } else {
        settings = const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 10,
        );
      }
      _locationSubscription = Geolocator.getPositionStream(
        locationSettings: settings,
      ).listen(
        (position) {
          if (_sharingAssignmentId != assignmentId) return;
          WorkerApi.updateJobLocation(
            assignmentId,
            latitude: position.latitude,
            longitude: position.longitude,
            accuracyMeters: position.accuracy,
          ).ignore(); // A temporary network failure must not stop the GPS stream.
        },
        onError: (_) {
          _locationPermissionBlocked = true;
          unawaited(_stopLocationStream());
        },
      );
    } catch (_) {
      _locationPermissionBlocked = true;
    }
  }

  Future<void> _loadAssignedJob() async {
    _photoHeaders = null;
    final version = ++_detailVersion;
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final jobs = await WorkerApi.getAssignedJobs();
      if (!mounted || version != _detailVersion) return;

      if (jobs.isEmpty) {
        _locationTimer?.cancel();
        _locationTimer = null;
        _sharingAssignmentId = null;
        _contactRefreshTimer?.cancel();
        unawaited(_stopLocationStream());
        _locationSharingEnabled = false;
        _jobDetail = null;
        if (mounted) {
          setState(() {
            _loading = false;
          });
        }
        return;
      }

      // Open the selected assignment when launched from a job card;
      // otherwise keep the existing first-job fallback.
      final matchingJobs = widget.assignmentId == null
          ? jobs
          : jobs.where((job) => job['id'] == widget.assignmentId).toList();
      if (matchingJobs.isEmpty) {
        _locationTimer?.cancel();
        _locationTimer = null;
        _sharingAssignmentId = null;
        _contactRefreshTimer?.cancel();
        unawaited(_stopLocationStream());
        _locationSharingEnabled = false;
        _jobDetail = null;
        if (mounted) {
          setState(() {
            _error = AirwayText.tr('This job is no longer assigned to your account.', 'यह जॉब अब आपके खाते को असाइन नहीं है।');
            _loading = false;
          });
        }
        return;
      }

      // Get full job details for this exact assignment.
      final selectedJob = matchingJobs.first;
      final detail = await WorkerApi.getJobDetail(selectedJob['id'] as int);
      final parsedDetail = WorkerAssignmentDetail.fromMap(detail);
      var hasRatedCustomer = false;
      try {
        final ratings = await RatingApi.fetchUserRatings();
        hasRatedCustomer = ratings.any((rating) =>
            rating.bookingId == parsedDetail.bookingId &&
            rating.ratingType == 'worker');
      } catch (_) {
        // Keep the job screen usable if rating history is temporarily unavailable.
      }
      if (mounted && version == _detailVersion) {
        _cashStatusStale = false;
        _locationSharingEnabled = _locationSharingEnabled &&
            _jobDetail?.assignmentId == parsedDetail.assignmentId &&
            parsedDetail.assignment.locationSharingEnabled;
        _jobDetail = parsedDetail;
        _scheduleContactUnlock(parsedDetail);
        setState(() {
          _hasRatedCustomer = hasRatedCustomer;
          _adminReviewPending = selectedJob['start_otp_exception_status'] == 'pending';
          _loading = false;
        });
        _configureLocationSharing(parsedDetail);
        _loadJobDisputes(parsedDetail.bookingId);
      }
    } on AssignmentClosed {
      if (mounted && version == _detailVersion) _clearClosedJob();
    } catch (e) {
      if (mounted && version == _detailVersion) {
        setState(() {
          _error = AirwayText.tr('Could not load assigned job: $e', 'असाइन की गई जॉब लोड नहीं हो सकी: $e');
          _loading = false;
        });
      }
    }
  }

  void _clearClosedJob() {
    _detailVersion++;
    _locationTimer?.cancel();
    _contactRefreshTimer?.cancel();
    _sharingAssignmentId = null;
    _locationSharingEnabled = false;
    unawaited(_stopLocationStream());
    setState(() {
      _loading = false;
      _photoHeaders = null;
      _jobDetail = null;
      _error = AirwayText.tr('This visit is no longer assigned to you. Check Jobs → History.',
          'यह काम अब आपको असाइन नहीं है। काम → इतिहास देखें।');
    });
  }

  void _scheduleContactUnlock(WorkerAssignmentDetail job) {
    _contactRefreshTimer?.cancel();
    if (job.status == BookingStatus.completed && job.cashCollection['status'] != 'settled') {
      _contactRefreshTimer = Timer(const Duration(seconds: 25), _refreshContactAccess);
      return;
    }
    if (job.status == BookingStatus.assigned || job.status == BookingStatus.confirmed) {
      _contactRefreshTimer = Timer(const Duration(seconds: 25), _refreshContactAccess);
      return;
    }
    if (job.status != BookingStatus.inProgress) return;

    // Keep checking after unlock too: a reschedule or terminal status must
    // revoke a phone number that was previously visible in this screen.
    if (job.customerContactAvailable || _locationSharingEnabled) {
      _contactRefreshTimer = Timer(const Duration(minutes: 1), _refreshContactAccess);
      return;
    }
    if (job.customerContactAvailableAt == null) return;

    final delay = job.customerContactAvailableAt!.difference(DateTime.now());
    final refreshAfter = delay.isNegative
        ? const Duration(minutes: 1)
        : (delay > const Duration(minutes: 5)
            ? const Duration(minutes: 5)
            : delay + const Duration(seconds: 3));
    _contactRefreshTimer = Timer(refreshAfter, _refreshContactAccess);
  }

  Future<void> _refreshContactAccess() async {
    final current = _jobDetail;
    if (!mounted || current == null || _loading ||
        (!_locationSharingEnabled && WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed)) return;
    if (_isActionInProgress) {
      _scheduleContactUnlock(current);
      return;
    }
    final version = ++_detailVersion;
    try {
      final data = await WorkerApi.getJobDetail(current.assignmentId);
      if (!mounted || version != _detailVersion || _jobDetail != current) return;
      final updated = WorkerAssignmentDetail.fromMap(data);
      setState(() {
        _jobDetail = updated;
        if (!_locationConsentRequestInProgress &&
            !updated.assignment.locationSharingEnabled) {
          _locationSharingEnabled = false;
        }
        _cashStatusStale = false;
      });
      _configureLocationSharing(updated);
      _scheduleContactUnlock(updated);
    } on AssignmentClosed {
      if (mounted && version == _detailVersion && _jobDetail == current) _clearClosedJob();
    } catch (_) {
      if (!mounted || version != _detailVersion || _jobDetail != current) return;
      if (current.status == BookingStatus.completed) setState(() => _cashStatusStale = true);
      _scheduleContactUnlock(current);
    }
  }

  Future<void> _markJobArrived() async {
    final job = _jobDetail;
    if (!mounted || job == null || _isActionInProgress) return;
    setState(() => _isActionInProgress = true);
    try {
      Position? position;
      try {
        if (await Geolocator.isLocationServiceEnabled()) {
          var permission = await Geolocator.checkPermission();
          if (permission == LocationPermission.denied) {
            permission = await Geolocator.requestPermission();
          }
          if (permission != LocationPermission.denied &&
              permission != LocationPermission.deniedForever) {
            position = await Geolocator.getCurrentPosition(
              locationSettings: const LocationSettings(
                accuracy: LocationAccuracy.high,
                timeLimit: Duration(seconds: 12),
              ),
            );
          }
        }
      } catch (_) {
        // Arrival must still be recordable when GPS is unavailable.
      }
      await WorkerApi.markJobArrived(
        job.assignmentId,
        latitude: position?.latitude,
        longitude: position?.longitude,
        accuracyMeters: position != null && position.accuracy <= 1000
            ? position.accuracy
            : null,
      );
      await _loadAssignedJob();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(position == null
            ? 'Arrival time saved. GPS location was unavailable.'
            : 'Arrival time and GPS location saved.')),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not record arrival: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isActionInProgress = false);
    }
  }

  Future<void> _withdrawExtraWork(int bookingId, int proposalId) async {
    if (_isActionInProgress) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(AirwayText.tr('Withdraw this proposal?', 'यह प्रस्ताव वापस लें?')),
        content: Text(AirwayText.tr('The original visit stays booked. You can send a corrected quote.', 'मूल विज़िट बुक रहेगी। सुधारा हुआ अनुमान भेज सकते हैं।')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: Text(AirwayText.tr('Keep', 'रखें'))),
          FilledButton(onPressed: () => Navigator.pop(dialog, true), child: Text(AirwayText.tr('Withdraw', 'वापस लें'))),
        ],
      ),
    );
    if (confirmed != true || !mounted || _isActionInProgress) return;
    setState(() => _isActionInProgress = true);
    try {
      await WorkerApi.withdrawExtraWork(bookingId, proposalId);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(AirwayText.tr('Could not withdraw. Check the latest customer decision.', 'प्रस्ताव वापस नहीं हुआ। ग्राहक का नया निर्णय देखें।')),
        ));
      }
    } finally {
      if (mounted) {
        setState(() => _isActionInProgress = false);
        await _loadAssignedJob();
      }
    }
  }

  Future<void> _proposeExtraWork() async {
    final job = _jobDetail;
    if (job == null || job.status != BookingStatus.inProgress || _isActionInProgress) return;
    final proposal = await showModalBottomSheet<VisitExtras>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (_) => const ExtraServiceSheet(),
    );
    if (proposal == null || !mounted) return;
    setState(() => _isActionInProgress = true);
    try {
      final extraWork = await WorkerApi.proposeExtraWork(
        job.bookingId,
        reason: proposal.reason,
        items: proposal.items,
        additionalDurationMinutes: proposal.minutes,
      );
      await _loadAssignedJob();
      if (!mounted) return;
      final payout = extraWork['worker_payout_amount']?.toString();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            payout == null
                ? 'Extra-work request sent. Wait for customer approval.'
                : 'Request sent. Your additional payout after approval and payment: ₹$payout.',
          ),
          duration: const Duration(seconds: 5),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not send extra-work request: ' + e.toString())));
    } finally {
      if (mounted) setState(() => _isActionInProgress = false);
    }
  }

  Future<void> _raiseJobDispute(WorkerAssignmentDetail job) async {
    final descriptionController = TextEditingController();
    var category = 'service_quality';
    var outcome = 'investigation';
    File? evidencePhoto;
    final payload = await showDialog<Map<String, String>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text(AirwayText.tr('Report a job concern', 'जॉब से जुड़ी समस्या रिपोर्ट करें')),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              DropdownButtonFormField<String>(
                value: category,
                decoration: InputDecoration(labelText: AirwayText.tr('Concern type', 'समस्या का प्रकार')),
                items: [
                  DropdownMenuItem(value: 'service_quality', child: Text(AirwayText.tr('Service quality', 'सेवा की गुणवत्ता'))),
                  DropdownMenuItem(value: 'damage', child: Text(AirwayText.tr('Property damage', 'संपत्ति को नुकसान'))),
                  DropdownMenuItem(value: 'payment', child: Text(AirwayText.tr('Payment', 'भुगतान'))),
                  DropdownMenuItem(value: 'customer_conduct', child: Text(AirwayText.tr('Customer conduct', 'ग्राहक का व्यवहार'))),
                  DropdownMenuItem(value: 'safety', child: Text(AirwayText.tr('Safety concern', 'सुरक्षा संबंधी समस्या'))),
                  DropdownMenuItem(value: 'other', child: Text(AirwayText.tr('Other', 'अन्य'))),
                ],
                onChanged: (value) => setDialogState(() => category = value ?? category),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                value: outcome,
                decoration: InputDecoration(labelText: AirwayText.tr('Support needed', 'किस सहायता की ज़रूरत है?')),
                items: [
                  DropdownMenuItem(value: 'investigation', child: Text(AirwayText.tr('Investigation', 'जाँच'))),
                  DropdownMenuItem(value: 'rework', child: Text(AirwayText.tr('Service recovery', 'दोबारा सेवा'))),
                  DropdownMenuItem(value: 'refund_review', child: Text(AirwayText.tr('Payment review', 'भुगतान की समीक्षा'))),
                  DropdownMenuItem(value: 'other', child: Text(AirwayText.tr('Other', 'अन्य'))),
                ],
                onChanged: (value) => setDialogState(() => outcome = value ?? outcome),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: descriptionController,
                maxLines: 4,
                maxLength: 5000,
                decoration: InputDecoration(
                  labelText: AirwayText.tr('Describe the concern', 'समस्या का विवरण दें'),
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () async {
                    final picked = await ImagePicker().pickImage(
                      source: ImageSource.gallery,
                      imageQuality: 85,
                    );
                    if (picked != null) {
                      setDialogState(() => evidencePhoto = pickedFile(picked));
                    }
                  },
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  label: Text(evidencePhoto == null
                      ? AirwayText.tr('Attach evidence photo (optional)', 'सबूत की फ़ोटो जोड़ें (वैकल्पिक)')
                      : AirwayText.tr('Evidence photo selected', 'सबूत की फ़ोटो चुनी गई')),
                ),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: Text(AirwayText.tr('Cancel', 'रद्द करें'))),
            FilledButton(
              onPressed: () {
                if (descriptionController.text.trim().isEmpty) return;
                Navigator.pop(dialogContext, {
                  'category': category,
                  'requested_outcome': outcome,
                  'description': descriptionController.text.trim(),
                });
              },
              child: Text(AirwayText.tr('Submit', 'जमा करें')),
            ),
          ],
        ),
      ),
    );
    descriptionController.dispose();
    if (payload == null || !mounted) return;
    try {
      final dispute = await BookingApi.createDispute(
        bookingId: job.bookingId,
        category: payload['category']!,
        description: payload['description']!,
        requestedOutcome: payload['requested_outcome']!,
      );
      var message = AirwayText.tr(
        'Your concern was sent to AIRway support.',
        'आपकी समस्या AIRway सपोर्ट को भेज दी गई है।',
      );
      if (evidencePhoto != null) {
        try {
          await BookingApi.uploadDisputeEvidence(
            disputeId: int.parse(dispute['id'].toString()),
            photo: evidencePhoto!,
          );
        } catch (uploadError) {
          message = AirwayText.tr(
            'Report submitted, but evidence upload failed: $uploadError',
            'रिपोर्ट भेज दी गई, लेकिन सबूत अपलोड नहीं हुआ: $uploadError',
          );
        }
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
      await _loadAssignedJob();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Could not submit concern: $e', 'समस्या भेजी नहीं जा सकी: $e'))),
      );
    }
  }

  Future<void> _loadJobDisputes(int bookingId) async {
    try {
      final all = await BookingApi.getDisputes();
      if (!mounted) return;
      setState(() {
        _jobDisputes = all.where((item) =>
            int.tryParse(item['booking_id']?.toString() ?? '') == bookingId).toList();
      });
    } catch (_) {
      // Keep the assigned-job flow available if support history is unavailable.
    }
  }

  Widget _buildDisputeHistoryCard() {
    if (_jobDisputes.isEmpty) return const SizedBox.shrink();
    return Card(
      color: Colors.white,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: Color(0xFFEAE6DE)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.history_rounded, color: Color(0xFF315C46)),
            const SizedBox(width: 9),
            Expanded(child: Text(
              AirwayText.tr('Support case history', 'सपोर्ट केस का इतिहास'),
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
            )),
          ]),
          const SizedBox(height: 8),
          for (final item in _jobDisputes) ...[
            Row(children: [
              Expanded(child: Text(
                (item['category']?.toString() ?? 'other').replaceAll('_', ' '),
                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
              )),
              Text(
                (item['status']?.toString() ?? 'open').replaceAll('_', ' ').toUpperCase(),
                style: const TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF315C46), fontSize: 10),
              ),
            ]),
            if ((item['resolution_note']?.toString() ?? '').isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(item['resolution_note'].toString(),
                  style: const TextStyle(color: WorkerLook.muted, fontSize: 12)),
            ],
            for (final event in (item['status_history'] as List? ?? const []).whereType<Map>())
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '${(event['to_status']?.toString() ?? '').replaceAll('_', ' ').toUpperCase()}${(event['note']?.toString() ?? '').isNotEmpty ? ' — ${event['note']}' : ''}',
                  style: const TextStyle(color: WorkerLook.muted, fontSize: 11),
                ),
              ),
            finalEvidenceCount(item),
            if (_jobDisputes.last != item) const Divider(height: 16),
          ],
        ]),
      ),
    );
  }

  Widget finalEvidenceCount(Map<String, dynamic> item) {
    final files = item['evidence_files'] as List? ?? const [];
    if (files.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(
        AirwayText.tr('${files.length} evidence photo(s) attached', '${files.length} सबूत की फ़ोटो संलग्न'),
        style: const TextStyle(color: WorkerLook.muted, fontSize: 11),
      ),
    );
  }


  Widget _buildReworkCaseCard(WorkerAssignmentDetail job) {
    final recovery = job.reworkCase;
    if (recovery == null) return const SizedBox.shrink();
    final evidence = (recovery['evidence_files'] as List? ?? [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    return Card(
      color: const Color(0xFFFFFBF2),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Color(0xFFF0DFC1)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.replay_circle_filled_rounded, color: Color(0xFF9A6418)),
            const SizedBox(width: 8),
            Expanded(child: Text(
              AirwayText.tr('Service recovery instructions', 'सेवा सुधार के निर्देश'),
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
            )),
            Text(
              (recovery['category']?.toString() ?? 'other').replaceAll('_', ' '),
              style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700),
            ),
          ]),
          const SizedBox(height: 9),
          Text(
            recovery['description']?.toString() ?? '',
            style: const TextStyle(fontSize: 13, height: 1.4),
          ),
          if ((recovery['resolution_note']?.toString() ?? '').isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              'AIRway decision: ${recovery['resolution_note']}',
              style: const TextStyle(fontSize: 12, color: WorkerLook.muted),
            ),
          ],
          for (final event in (recovery['status_history'] as List? ?? const []).whereType<Map>())
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '${(event['to_status']?.toString() ?? '').replaceAll('_', ' ').toUpperCase()}${(event['note']?.toString() ?? '').isNotEmpty ? ' — ${event['note']}' : ''}',
                style: const TextStyle(fontSize: 11, color: WorkerLook.muted),
              ),
            ),
          if (evidence.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              AirwayText.tr('Customer evidence', 'ग्राहक के सबूत'),
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: 104,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: evidence.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (context, index) {
                  final photo = evidence[index];
                  final url = photo['photo_url']?.toString() ?? '';
                  return WorkerPhoto(url, width: 104, height: 104,
                      headers: _photoHeaders ??= WorkerApi.getAuthHeaders());
                },
              ),
            ),
          ],
        ]),
      ),
    );
  }

  Future<void> _requestEmergencyReplacement(WorkerAssignmentDetail job) async {
    final confirmed = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: Text(AirwayText.tr('Request emergency replacement?', 'आपातकालीन बदलने का अनुरोध?')),
      content: Text(AirwayText.tr('AIRway will review your request. The visit remains assigned until operations confirms a replacement.', 'AIRway अनुरोध की समीक्षा करेगा। पुष्टि तक सेवा आपके नाम रहेगी।')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(AirwayText.tr('Back', 'वापस'))),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(AirwayText.tr('Send request', 'अनुरोध भेजें'))),
      ],
    ));
    if (confirmed != true || !mounted) return;
    try {
      await BookingApi.request('/api/v1/bookings/${job.bookingId}/replacement/',
          method: 'POST', data: {'reason': 'worker_emergency'});
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AirwayText.tr('Request sent to AIRway operations.', 'अनुरोध AIRway को भेजा गया।'))));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  Widget _buildDisputeCard(WorkerAssignmentDetail job) {
    final canReport = job.status == BookingStatus.inProgress ||
        job.status == BookingStatus.completed;
    final canReplace = job.status == BookingStatus.assigned || job.status == BookingStatus.confirmed;
    if (!canReport && !canReplace) return const SizedBox.shrink();
    return Card(
      color: Colors.white,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: Color(0xFFEAE6DE)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.support_agent_rounded, color: Color(0xFF315C46)),
            const SizedBox(width: 9),
            Expanded(child: Text(
              AirwayText.tr('AIRway support', 'AIRway सहायता'),
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
            )),
          ]),
          const SizedBox(height: 7),
          Text(AirwayText.tr(
            'If there is a safety, conduct, payment or service concern, report it to AIRway support for review.',
            'सुरक्षा, व्यवहार, भुगतान या सेवा से जुड़ी समस्या होने पर AIRway सपोर्ट को रिपोर्ट करें।',
          ), style: const TextStyle(color: WorkerLook.muted, fontSize: 13)),
          const SizedBox(height: 10),
          if (canReplace) SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _isActionInProgress ? null : () => _requestEmergencyReplacement(job),
              icon: const Icon(Icons.support_agent_rounded),
              label: Text(AirwayText.tr('Request emergency replacement', 'आपातकालीन बदलने का अनुरोध')),
            ),
          ),
          if (canReport) SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _isActionInProgress ? null : () => _raiseJobDispute(job),
              icon: const Icon(Icons.flag_outlined),
              label: Text(AirwayText.tr('Report a concern', 'समस्या रिपोर्ट करें')),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _buildExtraWorkCard(WorkerAssignmentDetail job) {
    final hold = extraWorkHold(job.extraWorkRequests);
    final canPropose = job.status == BookingStatus.inProgress && hold == null;
    if (!canPropose && job.extraWorkRequests.isEmpty) return const SizedBox.shrink();
    return Card(
      color: Colors.white,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: Color(0xFFEAE6DE)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: const Color(0xFFF1EDFF),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(Icons.add_task_rounded, color: Color(0xFF315C46), size: 19),
            ),
            const SizedBox(width: 9),
            Expanded(child: Text(
              AirwayText.tr('Additional work', 'अतिरिक्त काम'),
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
            )),
          ]),
          if (canPropose) ...[
            const SizedBox(height: 7),
            Text(
              AirwayText.tr('If the customer needs work beyond the booked service, send a priced request. Do not start or charge for it until the customer approves.',
                  'ग्राहक को बुक सेवा से अधिक काम चाहिए तो कीमत के साथ अनुरोध भेजें। ग्राहक की मंज़ूरी से पहले काम शुरू न करें और शुल्क न लें।'),
              style: const TextStyle(color: WorkerLook.muted, fontSize: 13),
            ),
          ],
          if (job.extraWorkRequests.isNotEmpty) ...[
            const SizedBox(height: 14),
            const Divider(),
            Text(AirwayText.tr('Request history', 'अनुरोध का इतिहास'), style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            ...job.extraWorkRequests.map((request) {
              final status = request['status']?.toString() ?? 'pending_customer';
              final label = switch (status) {
                'approved' => 'Approved',
                'rejected' => 'Declined',
                'expired' => 'Expired',
                'cancelled' => 'Cancelled',
                _ => 'Awaiting customer',
              };
              final labelColor = switch (status) {
                'approved' => AirwayColors.success,
                'rejected' || 'cancelled' => AirwayColors.error,
                'expired' => AirwayColors.warning,
                _ => const Color(0xFF315C46),
              };
              final labelBackground = switch (status) {
                'approved' => AirwayColors.successSoft,
                'rejected' || 'cancelled' => AirwayColors.errorSoft,
                'expired' => AirwayColors.warningSoft,
                _ => const Color(0xFFF1EDFF),
              };
              final paymentStatus = request['payment_status']?.toString() ?? 'not_due';
              final paymentLabel = paymentStatus == 'paid'
                  ? 'Paid'
                  : paymentStatus == 'pending'
                      ? request['payment_choice'] == 'add_to_balance'
                          ? 'Included in final payment after OTP'
                          : 'Online payment due before completion'
                      : '';
              final items = (request['line_items'] as List? ?? [])
                  .whereType<Map>()
                  .map((item) => item['description']?.toString() ?? '')
                  .where((value) => value.isNotEmpty)
                  .join(', ');
              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF3F7F3),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xFFEAE6DE)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                                decoration: BoxDecoration(
                                  color: labelBackground,
                                  borderRadius: BorderRadius.circular(20),
                                ),
                                child: Text(
                                  label,
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    color: labelColor,
                                    fontSize: 11,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          Text('₹${request['total_amount'] ?? '0.00'}', style: const TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF315C46))),
                        ],
                      ),
                      if ((request['reason']?.toString() ?? '').isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(request['reason'].toString()),
                        ),
                      if (items.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(items, style: TextStyle(fontSize: 12, color: WorkerLook.muted)),
                        ),
                      if ((request['additional_duration_minutes'] as num? ?? 0) > 0)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            'Additional time: ${request['additional_duration_minutes']} minutes',
                            style: const TextStyle(fontSize: 12, color: WorkerLook.muted),
                          ),
                        ),
                      if (status == 'approved' && workerPaise(request['worker_payout_amount']) != null)
                        Text(AirwayText.tr('Your share after settlement · ${workerMoney(workerPaise(request['worker_payout_amount']))}', 'सेटलमेंट के बाद आपकी कमाई · ${workerMoney(workerPaise(request['worker_payout_amount']))}'),
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                      if (job.status == BookingStatus.inProgress && status == 'pending_customer' && request['id'] is int)
                        TextButton.icon(
                          onPressed: _isActionInProgress ? null
                              : () => _withdrawExtraWork(job.bookingId, request['id'] as int),
                          icon: const Icon(Icons.undo_rounded, size: 17),
                          label: Text(AirwayText.tr('Withdraw proposal', 'प्रस्ताव वापस लें')),
                        ),
                      if (paymentLabel.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(paymentLabel, style: TextStyle(fontSize: 12, color: WorkerLook.muted)),
                        ),
                      if ((request['customer_response_note']?.toString() ?? '').isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(AirwayText.tr('Customer note: ${request['customer_response_note']}', 'ग्राहक का संदेश: ${request['customer_response_note']}')),
                        ),
                    ],
                  ),
                ),
              );
            }),
          ],
          if (canPropose) ...[
            const SizedBox(height: 10),
            SizedBox(width: double.infinity, child: FilledButton.icon(
              onPressed: _isActionInProgress ? null : _proposeExtraWork,
              icon: const Icon(Icons.add_task_rounded),
              label: Text(AirwayText.tr('Add a service', 'सेवा जोड़ें')),
            )),
          ],
        ]),
      ),
    );
  }

  Future<void> _recordCashReceived(WorkerAssignmentDetail job) async {
    final amount = job.cashCollection['amount']?.toString();
    if (_cashStatusStale || amount == null || job.cashCollection['status'] != 'available' || _isActionInProgress) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(AirwayText.tr('Report ₹$amount in cash?', '₹$amount नकद मिले?')),
        content: Text(AirwayText.tr(
          'Confirm only if you have ₹$amount in cash for the whole appointment. The customer must confirm in AIRway. Never report UPI as cash.',
          'पूरे अपॉइंटमेंट के ₹$amount नकद मिले हों तभी आगे बढ़ें। ग्राहक AIRway में पुष्टि करेंगे। UPI को नकद दर्ज न करें।',
        )),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(AirwayText.tr('Cancel', 'रद्द करें')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(AirwayText.tr('Ask customer to confirm', 'ग्राहक से पुष्टि माँगें')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    await _refreshContactAccess();
    if (!mounted || _isActionInProgress) return;
    if (_cashStatusStale || _jobDetail?.cashCollection['status'] != 'available' ||
        _jobDetail?.cashCollection['amount']?.toString() != amount ||
        _jobDetail?.cashCollection['declined'] != job.cashCollection['declined'] ||
        _jobDetail?.assignmentId != job.assignmentId) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AirwayText.tr(
          'The payment status changed. Check the appointment before collecting cash.',
          'भुगतान की स्थिति बदल गई है। नकद लेने से पहले अपॉइंटमेंट जाँचें।'))));
      return;
    }
    setState(() {
      _detailVersion++;
      _isActionInProgress = true;
    });
    try {
      final result = await WorkerApi.recordCashReceived(job.assignmentId, amount);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(result['payment_status'] == 'awaiting_customer'
              ? AirwayText.tr('Waiting for customer confirmation.', 'ग्राहक की पुष्टि बाकी है।')
              : AirwayText.tr('Refresh the job to check payment.', 'भुगतान देखने के लिए जॉब रीफ़्रेश करें।')),
        ),
      );
      await _loadAssignedJob();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Cash report unconfirmed. Do not collect again. Refreshing the job.',
            'नकद की पुष्टि नहीं हुई है। दोबारा पैसे न लें। जॉब रीफ़्रेश हो रही है।'))),
      );
      await _loadAssignedJob();
    } finally {
      if (mounted) setState(() => _isActionInProgress = false);
    }
  }

  Future<void> _completeJob() async {
    if (!mounted || _jobDetail == null) return;
    final hasCompletionPhoto = _jobDetail!.workEvidence.any(
      (evidence) => evidence['stage'] == 'after',
    );
    if (!hasCompletionPhoto) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AirwayText.tr(
            'Capture at least one completion photo using the AIRway camera before requesting the customer OTP.',
            'ग्राहक OTP माँगने से पहले AIRway कैमरे से कम-से-कम एक completion photo लें।',
          )),
        ),
      );
      return;
    }
    setState(() => _isActionInProgress = true);
    try {
      final issued = await WorkerApi.completeJob(_jobDetail!.assignmentId);
      if (!mounted) return;
      setState(() => _isActionInProgress = false);
      if (issued['otp_required'] != true) {
        throw Exception(issued['detail'] ?? 'Could not request completion code.');
      }
      final t = AirwayText.tr;
      var digits = '';
      final code = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (dialog) => StatefulBuilder(
          builder: (_, update) => AlertDialog(
            scrollable: true,
            title: Text(t('Verify service completion', 'सेवा पूरी होने की पुष्टि करें')),
            content: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(t('After the customer checks your work, ask for the 4-digit completion code on their AIRway Home screen.',
                  'ग्राहक के काम जाँचने के बाद उनकी AIRway होम स्क्रीन पर दिखा 4 अंकों का अंतिम कोड माँगें।')),
              const SizedBox(height: 16),
              TextField(
                autofocus: true, keyboardType: TextInputType.number,
                maxLength: 4, textAlign: TextAlign.center,
                style: WorkerLook.page.copyWith(letterSpacing: 4),
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: InputDecoration(
                  labelText: t('Completion OTP', 'समाप्ति OTP'), counterText: '',
                ),
                onChanged: (value) => update(() => digits = value),
              ),
            ]),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialog),
                  child: Text(t('Cancel', 'रद्द करें'))),
              FilledButton(
                onPressed: digits.length == 4 ? () => Navigator.pop(dialog, digits) : null,
                child: Text(t('Verify & complete', 'पुष्टि करें और पूरा करें')),
              ),
            ],
          ),
        ),
      );
      if (code == null || !mounted) {
        await _loadAssignedJob();
        return;
      }
      setState(() => _isActionInProgress = true);
      final result = await WorkerApi.completeJob(
        _jobDetail!.assignmentId,
        otp: code,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(result['detail']?.toString() ?? AirwayText.tr('Completion verified.', 'सेवा पूरी होने की पुष्टि हो गई।'))),
        );
        await _loadAssignedJob();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AirwayText.tr('Completion verification failed: $e', 'सेवा पूरी होने की पुष्टि विफल: $e'))),
        );
      }
    } finally {
      if (mounted) setState(() => _isActionInProgress = false);
    }
  }
  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return WorkerPage(
        appBar: AppBar(title: Text(AirwayText.tr('Assigned Job', 'असाइन की गई जॉब'))),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    if (_error != null) {
      return WorkerPage(
        appBar: AppBar(title: Text(AirwayText.tr('Assigned Job', 'असाइन की गई जॉब'))),
        body: WorkerRetry(title: _error!, onRetry: _loadAssignedJob),
      );
    }

    if (_jobDetail == null) {
      return WorkerPage(
        appBar: AppBar(title: Text(AirwayText.tr('Assigned Job', 'असाइन की गई जॉब'))),
        body: Center(child: Text(AirwayText.tr('No assigned job', 'कोई जॉब असाइन नहीं है'))),
      );
    }

    final job = _jobDetail!;
    final waiting = job.status == BookingStatus.assigned || job.status == BookingStatus.confirmed;
    final showOtp = waiting && job.assignment.arrivedAt != null;
    final active = job.status == BookingStatus.inProgress;
    final completed = job.status == BookingStatus.completed;
    final pinned = ((waiting && !showOtp) || active) &&
        MediaQuery.sizeOf(context).height >= 440 && MediaQuery.viewInsetsOf(context).bottom == 0 &&
        MediaQuery.textScalerOf(context).scale(14) <= 21;
    final t = AirwayText.tr;
    return WorkerPage(
      appBar: AppBar(title: Text('${t('Job', 'काम')} #${job.bookingId}')),
      bottomNavigationBar: pinned ? WorkerActionBar(child: _buildActions(job)) : null,
      body: RefreshIndicator(
        onRefresh: _loadAssignedJob,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
          children: [
            _jobProgress(job),
            if (waiting || active) _nextJobStep(job, showOtp: showOtp, active: active),
            if (showOtp)
              Card(child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 16, 14, 6),
                child: WorkerStartOtp(
                  key: ValueKey(job.assignmentId),
                  assignmentId: job.assignmentId,
                  adminReviewPending: _adminReviewPending,
                  onChanged: () async {
                    if (mounted) await _loadAssignedJob();
                  },
                ),
              )),
            if (completed) _buildPaymentInfo(job),
            if (active) ...[
              _buildQuoteCard(job),
              _buildExtraWorkCard(job),
              _buildEvidenceCard(job),
            ],
            if (!pinned && !showOtp && (waiting || active)) _buildActions(job),
            if (completed)
              Card(child: ExpansionTile(
                title: Text(AirwayText.tr('Visit details', 'विज़िट की जानकारी'), style: WorkerLook.title),
                leading: const Icon(Icons.event_note_outlined, size: 20),
                children: [_buildScheduleInfo(job), _buildCustomerInfo(job), _buildServiceInfo(job)],
              ))
            else ...[
              _buildScheduleInfo(job),
              _buildCustomerInfo(job),
              _buildServiceInfo(job),
            ],
            if (_canShareLocation(job))
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AirwayColors.primarySoft,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.location_on_outlined, size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            AirwayText.tr(
                              'Optional. AIRway shares your live location with this customer from 30 minutes before the visit. Keep this job open. Sharing can continue with the screen locked and stops when you tap Stop, leave the job or finish it.',
                              'वैकल्पिक। विज़िट से 30 मिनट पहले से AIRway इस ग्राहक को आपकी लाइव लोकेशन दिखाता है। जॉब खुली रखें। स्क्रीन लॉक होने पर भी शेयरिंग चल सकती है। रोकें दबाने, जॉब से बाहर जाने या काम पूरा होने पर यह बंद हो जाती है।',
                            ),
                            style: const TextStyle(fontSize: 12, height: 1.4),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      AirwayText.tr(
                        'Customer visibility starts 30 minutes before the appointment. You can turn sharing off at any time.',
                        'ग्राहक को लोकेशन अपॉइंटमेंट से 30 मिनट पहले दिखेगी। आप कभी भी शेयरिंग बंद कर सकते हैं।',
                      ),
                      style: TextStyle(color: WorkerLook.muted, fontSize: 11),
                    ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: _locationConsentRequestInProgress
                            ? null
                            : () => _setLocationSharing(!_locationSharingEnabled),
                        icon: Icon(
                          _locationConsentRequestInProgress
                              ? Icons.hourglass_top_rounded
                              : _locationSharingEnabled
                                  ? Icons.location_off_outlined
                                  : Icons.my_location_rounded,
                        ),
                        label: Text(
                          _locationSharingEnabled
                              ? AirwayText.tr('Stop sharing', 'शेयरिंग बंद करें')
                              : AirwayText.tr('Share live location', 'लाइव लोकेशन साझा करें'),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            _buildAssignmentInfo(job),
            if (!completed) _buildPaymentInfo(job),
            if (!active) _buildQuoteCard(job),
            if (!active) _buildExtraWorkCard(job),
            if (!active) _buildEvidenceCard(job),
            _buildDisputeCard(job),
            _buildReworkCaseCard(job),
            _buildDisputeHistoryCard(),
            if (!waiting && !active) _buildActions(job),
          ],
        ),
      ),
    );
  }

  // Guidance reflects the very same stage and completion conditions as
  // _buildActions. It does not grant permission or change job transitions.
  Widget _nextJobStep(WorkerAssignmentDetail job, {required bool showOtp, required bool active}) {
    final t = AirwayText.tr;
    final hold = active ? extraWorkHold(job.extraWorkRequests) : null;
    final hasAfterPhoto = job.workEvidence.any((row) => row['stage'] == 'after');
    final (icon, title, detail) = switch (true) {
      _ when showOtp => (Icons.lock_outline_rounded, t('Verify start OTP', 'शुरू करने का OTP जाँचें'),
          t('Ask the customer for the start OTP and follow the verification steps below.',
              'ग्राहक से शुरू करने का OTP लें और नीचे दिए गए पुष्टि के चरण पूरे करें।')),
      _ when !active => (Icons.location_on_outlined, t('Travel to the appointment', 'अपॉइंटमेंट पर पहुँचें'),
          t('Check the address, time and work details. Mark arrival only when you reach the customer.',
              'पता, समय और काम की जानकारी देखें। ग्राहक के पास पहुँचने पर ही आगमन दर्ज करें।')),
      _ when hold != null => (Icons.pending_actions_outlined, t('Extra work pending', 'अतिरिक्त काम लंबित'),
          hold == 'Waiting for customer approval'
              ? t('Waiting for customer approval', 'ग्राहक की मंज़ूरी का इंतज़ार है')
              : t('Waiting for online payment', 'ऑनलाइन भुगतान का इंतज़ार है')),
      _ when hasAfterPhoto => (Icons.verified_outlined, t('Verify completion', 'काम पूरा होने की पुष्टि करें'),
          t('Review the finished work with the customer. Follow any pending estimate or approval steps before requesting the completion OTP.',
              'ग्राहक के साथ पूरा काम जाँचें। समाप्ति OTP माँगने से पहले लंबित अनुमान या मंज़ूरी के चरण पूरे करें।')),
      _ => (Icons.add_a_photo_outlined, t('Complete the agreed work', 'मंज़ूर काम पूरा करें'),
          t('Review any estimate or extra work requests. Add the completion photo when the work is done.',
              'अनुमान या अतिरिक्त काम के अनुरोध देखें। काम पूरा होने पर फ़ोटो जोड़ें।')),
    };
    return Card(
      color: WorkerLook.soft,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          WorkerIcon(icon),
          const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(t('Next step', 'अगला कदम'), style: WorkerLook.small),
            const SizedBox(height: 3),
            Text(title, style: WorkerLook.heading),
            const SizedBox(height: 4),
            Text(detail, style: WorkerLook.small),
          ])),
        ]),
      ),
    );
  }

  Widget _jobProgress(WorkerAssignmentDetail job) {
    final t = AirwayText.tr;
    final stage = switch (job.status) {
      BookingStatus.completed => 3,
      BookingStatus.inProgress => 2,
      BookingStatus.assigned || BookingStatus.confirmed => job.assignment.arrivedAt == null ? 0 : 1,
      _ => -1,
    };
    final labels = [
      t('Assigned', 'सौंपा गया'), t('Arrived', 'पहुंचे'),
      t('In progress', 'काम जारी'), t('Completed', 'पूरा हुआ'),
    ];
    return Card(child: Padding(
      padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        WorkerServiceHeading(
          title: job.serviceTitle,
          variant: job.variantTitle,
          reference: job.serviceUnitLabel?.isNotEmpty == true
              ? '${job.quantity} ${job.serviceUnitLabel}'
              : '${t('Quantity', 'मात्रा')} · ${job.quantity}',
          badge: stage < 0
              ? WorkerTag(BookingStatus.display(job.status), color: WorkerLook.muted)
              : null,
        ),
        if (stage >= 0) ...[
          const SizedBox(height: 14),
          if (WorkerLook.narrow(context, MediaQuery.sizeOf(context).width - 68)) ...[
            WorkerProgress((stage + 1) / labels.length, label: labels[stage]),
            const SizedBox(height: 8),
            Text('${stage + 1} / ${labels.length}  ·  ${labels[stage]}', style: WorkerLook.title),
          ] else
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (var i = 0; i < labels.length; i++)
                Expanded(child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: Column(children: [
                    AnimatedContainer(
                      duration: WorkerLook.motion(context, 260),
                      height: 4,
                      decoration: BoxDecoration(
                        color: i <= stage ? WorkerLook.green : WorkerLook.line,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Semantics(selected: i == stage, child: Text(labels[i], textAlign: TextAlign.center,
                        style: WorkerLook.small.copyWith(fontSize: 12,
                            color: i <= stage ? WorkerLook.green : WorkerLook.muted,
                            fontWeight: i == stage ? FontWeight.w700 : FontWeight.w400))),
                  ]),
                )),
            ]),
          if (stage == 0)
            Padding(padding: const EdgeInsets.only(top: 12),
              child: VisitCountdown(job.scheduledAt, _jobClock)),
          if (stage != 3 && job.workerPayout != null) ...[
            const Divider(height: 22),
            JobPay(job.workerPayout!.toStringAsFixed(2),
              label: t('Estimated service earnings', 'सेवा की अनुमानित कमाई'), rewards: job.eligibleRewardJobs),
          ],
        ],
      ]),
    ));
  }

  Widget _buildServiceInfo(WorkerAssignmentDetail job) {
    if (job.customerAnswers.isEmpty && job.formResponses.isEmpty &&
        job.addons.isEmpty && job.requiredMaterials.isEmpty &&
        job.notes?.isNotEmpty != true && job.issuePhotoUrl?.isNotEmpty != true) {
      return const SizedBox.shrink();
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(AirwayText.tr('Work details', 'काम की जानकारी'), style: WorkerLook.title),
            if (job.customerAnswers.isNotEmpty) ...[
              const Divider(height: 22),
              Text(AirwayText.tr('Customer selections', 'ग्राहक के चयन'), style: TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              for (final entry in job.customerAnswers.entries)
                if (!entry.key.endsWith('_id') &&
                    entry.key != 'vehicle_type' &&
                    entry.value != null && entry.value.toString().isNotEmpty)
                  Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    workerCustomerAnswerLabel(entry.key, entry.value),
                    style: TextStyle(color: WorkerLook.muted, fontSize: 12),
                  ),
                ),
            ],
            if (job.formResponses.isNotEmpty) ...[
              const Divider(height: 22),
              Text(AirwayText.tr('Service details', 'सेवा का विवरण'), style: TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              for (final answer in job.formResponses)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${answer['label'] ?? answer['key']}: ${answer['value']}',
                        style: TextStyle(color: WorkerLook.muted, fontSize: 12),
                      ),
                      if (answer['photo_url']?.toString().isNotEmpty == true)
                        Padding(
                          padding: const EdgeInsets.only(top: 7),
                          child: WorkerPhoto(answer['photo_url'].toString(),
                              headers: _photoHeaders ??= WorkerApi.getAuthHeaders()),
                        ),
                    ],
                  ),
                ),
            ],
            if (job.addons.isNotEmpty) ...[
              const Divider(height: 22),
              Text(AirwayText.tr('Add-ons', 'अतिरिक्त सेवाएँ'), style: TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              for (final addon in job.addons)
                Text(
                  '${addon['title']} × ${addon['quantity']}',
                  style: TextStyle(color: WorkerLook.muted, fontSize: 12),
                ),
            ],
            if (job.requiredMaterials.isNotEmpty) ...[
              const Divider(height: 22),
              Text(AirwayText.tr('Materials & tools to bring', 'साथ लाने वाली सामग्री और उपकरण'), style: const TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              for (final item in job.requiredMaterials)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text('• $item', style: TextStyle(color: WorkerLook.muted, fontSize: 12)),
                ),
            ],
            if (job.notes?.isNotEmpty == true) ...[
              const Divider(height: 22),
              Text(AirwayText.tr('Customer note', 'ग्राहक का नोट'), style: TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Text(job.notes!, style: TextStyle(color: WorkerLook.muted, fontSize: 12)),
            ],
            if (job.issuePhotoUrl?.isNotEmpty == true) ...[
              const Divider(height: 22),
              Text(AirwayText.tr('Customer issue photo', 'ग्राहक द्वारा साझा की गई समस्या की फ़ोटो'), style: TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              WorkerPhoto(job.issuePhotoUrl!, height: 220,
                  headers: _photoHeaders ??= WorkerApi.getAuthHeaders()),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildScheduleInfo(WorkerAssignmentDetail job) {
    return Card(
      child: ListTile(
        leading: const WorkerIcon(Icons.event_available_rounded),
        title: Text(_formatDateTime(job.scheduledAt)),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(AirwayText.tr('Service appointment', 'सेवा का अपॉइंटमेंट')),
            if (job.recurringVisit != null) ...[
              const SizedBox(height: 4),
              Text(
                'Recurring Car Wash • Visit #${job.recurringVisit!['visit_number'] ?? ''}',
                style: const TextStyle(fontWeight: FontWeight.w700, color: AirwayColors.primary),
              ),
              const SizedBox(height: 2),
              Text(AirwayText.tr('Prepaid under plan #${job.recurringVisit!['plan_id'] ?? ''}', 'प्लान #${job.recurringVisit!['plan_id'] ?? ''} के अंतर्गत प्रीपेड')),
            ],
            if (job.dropScheduledAt != null) ...[
              const SizedBox(height: 4),
              Text(AirwayText.tr('Expected drop-off: ${_formatDateTime(job.dropScheduledAt!)}', 'अपेक्षित ड्रॉप-ऑफ़: ${_formatDateTime(job.dropScheduledAt!)}')),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _openCustomerContact(WorkerAssignmentDetail job, {required bool message}) async {
    final phone = job.customerPhone;
    if (!job.customerContactAvailable || phone == null || phone.isEmpty) return;
    final uri = Uri(scheme: message ? 'sms' : 'tel', path: phone);
    final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Could not open the phone app.', 'फोन ऐप नहीं खुल सका।'))),
      );
    }
  }

  Future<void> _openCustomerMap(WorkerAssignmentDetail job) async {
    final latitude = job.addressLatitude;
    final longitude = job.addressLongitude;
    final query = latitude != null && longitude != null
        ? '$latitude,$longitude'
        : (job.address?.trim() ?? '');
    if (query.isEmpty) return;
    final uri = Uri.https('www.google.com', '/maps/search/', {'api': '1', 'query': query});
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Widget _buildCustomerInfo(WorkerAssignmentDetail job) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          WorkerInfo(Icons.person_outline_rounded, job.customerName),
          const SizedBox(height: 10),
          if (job.customerContactAvailable && job.customerPhone != null) ...[
            WorkerActions(
              secondary: OutlinedButton.icon(
                onPressed: () => _openCustomerContact(job, message: false),
                icon: const Icon(Icons.call_rounded),
                label: Text(AirwayText.tr('Call', 'कॉल करें')),
              ),
              primary: FilledButton.icon(
                onPressed: () => _openCustomerContact(job, message: true),
                icon: const Icon(Icons.sms_rounded),
                label: Text(AirwayText.tr('Message', 'मैसेज')),
              ),
            ),
          ] else if (job.customerContactAvailableAt != null) ...[
            Text(
              AirwayText.tr('Call and message unlock one hour before the appointment: ${_formatDateTime(job.customerContactAvailableAt!)}', 'कॉल और मैसेज अपॉइंटमेंट से एक घंटे पहले उपलब्ध होंगे: ${_formatDateTime(job.customerContactAvailableAt!)}'),
              style: const TextStyle(fontSize: 12, color: WorkerLook.muted),
            ),
          ] else if (job.assignment.acceptedAt == null) ...[
            Text(
              AirwayText.tr('Accept this job to view the exact customer address. Call and SMS unlock one hour before the appointment.', 'ग्राहक का पूरा पता देखने के लिए जॉब स्वीकार करें। कॉल और SMS अपॉइंटमेंट से एक घंटे पहले उपलब्ध होंगे।'),
              style: const TextStyle(fontSize: 12, color: WorkerLook.muted),
            ),
          ],
          if (job.address?.isNotEmpty == true) ...[
            const SizedBox(height: 8),
            WorkerInfo(Icons.location_on_outlined, job.address!),
            Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => _openCustomerMap(job),
                  icon: const Icon(Icons.directions_rounded),
                  label: Text(AirwayText.tr('Open location in Maps', 'Maps में लोकेशन खोलें')),
                ),
              ),
          ],
        ]),
      ),
    );
  }

  Widget _buildAssignmentInfo(WorkerAssignmentDetail job) {
    final a = job.assignment;
    final t = AirwayText.tr;
    return Card(child: ExpansionTile(
      leading: const WorkerIcon(Icons.history_rounded),
      title: Text(t('Job timeline', 'काम का समयक्रम')),
      childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
      children: [
        WorkerInfo(Icons.assignment_outlined, '${t('Assigned', 'सौंपा गया')} · ${_formatDateTimeIfNotNull(a.assignedAt)}'),
        if (a.acceptedAt != null)
          WorkerInfo(Icons.done_rounded, '${t('Accepted', 'स्वीकृत')} · ${_formatDateTime(a.acceptedAt!)}'),
        if (a.arrivedAt != null)
          WorkerInfo(Icons.place_outlined, '${t('Arrived', 'पहुंचे')} · ${_formatDateTime(a.arrivedAt!)}'),
        if (a.startedAt != null)
          WorkerInfo(Icons.play_circle_outline, '${t('Started', 'शुरू')} · ${_formatDateTime(a.startedAt!)}'),
        if (a.completedAt != null)
          WorkerInfo(Icons.task_alt_rounded, '${t('Completed', 'पूरा हुआ')} · ${_formatDateTime(a.completedAt!)}'),
      ],
    ));
  }

  Widget _buildPaymentInfo(WorkerAssignmentDetail job) {
    final t = AirwayText.tr;
    if (job.status != BookingStatus.completed) {
      if (job.paymentLabel == null) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: WorkerInfo(Icons.verified_user_outlined, job.paymentLabel!),
      );
    }
    final pay = job.earningBreakdown;
    final amount = workerPaise(pay['payout_before_offsets'] ?? job.workerPayout?.toStringAsFixed(2));
    final estimate = pay.isEmpty || pay['status'] == 'pending';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      WorkerCollectionCard(
        cash: job.cashCollection, fallback: job.paymentLabel,
        stale: _cashStatusStale, busy: _isActionInProgress,
        onRefresh: _refreshContactAccess, onCash: () => _recordCashReceived(job),
      ),
      if (amount != null || pay.isNotEmpty || job.extraEarnings.isNotEmpty)
        Card(child: Padding(padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (amount != null || pay.isNotEmpty) ...[
              Wrap(alignment: WrapAlignment.spaceBetween, spacing: 10, runSpacing: 4, children: [
                Text(estimate ? t('Estimated pay', 'अनुमानित कमाई') : t('Your service pay', 'आपकी कमाई'),
                    style: WorkerLook.title),
                Text(workerMoney(amount), style: WorkerLook.heading.copyWith(
                    color: Colors.black, fontSize: 25, fontWeight: FontWeight.w900)),
              ]),
              if (estimate)
                Text(t('Added once payment is confirmed.', 'भुगतान की पुष्टि के बाद जुड़ेगी।'),
                    style: WorkerLook.small)
              else if (pay['status'] == 'on_hold')
                Text(t('Under review by AIRway', 'AIRway जाँच कर रहा है'), style: WorkerLook.small)
              else if (['cod_cash_retained_amount', 'cod_remittance_offset_amount', 'recovery_offset_amount',
                  'partial_paid_amount', 'reservation_remainder']
                  .any((key) => (workerPaise(pay[key]) ?? 0) > 0))
                WorkerPaySplit(pay)
              else
                Text(earningStatus(pay), style: WorkerLook.small),
            ],
            for (final extra in job.extraEarnings) ...[
              const Divider(height: 20),
              WorkerAmounts(t('Extra work', 'अतिरिक्त काम'), workerMoney(workerPaise(extra['payout_before_offsets']))),
              WorkerPaySplit(extra),
            ],
          ]),
        )),
    ]);
  }

  Widget _buildQuoteCard(WorkerAssignmentDetail job) {
    final quote = job.quote;
    if (quote == null && !job.canSubmitQuote) return const SizedBox.shrink();
    final quoteStatus = quote?['status']?.toString() ?? '';
    final lineItems = (quote?['line_items'] as List? ?? [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(AirwayText.tr('Inspection estimate', 'निरीक्षण का अनुमान'), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            if (quote != null) ...[
              const SizedBox(height: 8),
              Text('Quote v${quote['version']} • ${quoteStatus.replaceAll('_', ' ')}',
                  style: TextStyle(color: WorkerLook.muted, fontSize: 12)),
              const SizedBox(height: 8),
              for (final item in lineItems)
                Padding(
                  padding: const EdgeInsets.only(bottom: 5),
                  child: Row(children: [
                    Expanded(child: Text('${item['description']} (${item['type']})',
                        style: TextStyle(color: WorkerLook.muted, fontSize: 12))),
                    Text('₹${item['line_total'] ?? '0'}',
                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
                  ]),
                ),
              const Divider(height: 18),
              Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                Text(AirwayText.tr('Estimate including tax', 'टैक्स सहित अनुमान'), style: TextStyle(fontWeight: FontWeight.w700)),
                Text('₹${quote['total_amount'] ?? '0'}',
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
              ]),
              if (quote['notes']?.toString().isNotEmpty == true) ...[
                const SizedBox(height: 7),
                Text(quote['notes'].toString(),
                    style: TextStyle(color: WorkerLook.muted, fontSize: 12)),
              ],
              if (quoteStatus == 'pending_customer') ...[
                const SizedBox(height: 8),
                Text(AirwayText.tr('Waiting for the customer to approve or request a revision.', 'ग्राहक की स्वीकृति या संशोधन अनुरोध की प्रतीक्षा है।'),
                    style: TextStyle(color: AirwayColors.primary, fontWeight: FontWeight.w700, fontSize: 12)),
              ],
              if (quote['worker_payout_amount'] != null) ...[
                const SizedBox(height: 6),
                Text(AirwayText.tr('Estimated service earnings: ${workerMoney(workerPaise(quote['worker_payout_amount']))}',
                    'सेवा की अनुमानित कमाई: ${workerMoney(workerPaise(quote['worker_payout_amount']))}'),
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
              ],
              if (quoteStatus == 'accepted' && quote['repair_payment_status'] != 'paid') ...[
                const SizedBox(height: 8),
                Text(AirwayText.tr('Waiting for the customer’s remaining payment. Do not begin repair yet.', 'ग्राहक के बाकी भुगतान की प्रतीक्षा करें। अभी मरम्मत शुरू न करें।'),
                    style: const TextStyle(color: Colors.orange, fontWeight: FontWeight.w700, fontSize: 12)),
              ],
              if (quoteStatus == 'accepted' && quote['repair_payment_status'] == 'paid' && quote['repair_started_at'] == null) ...[
                const SizedBox(height: 10),
                SizedBox(width: double.infinity, child: FilledButton.icon(
                  onPressed: _isActionInProgress ? null : () => _startApprovedRepair(job),
                  icon: const Icon(Icons.build_circle_outlined),
                  label: Text(AirwayText.tr('Start repair', 'मरम्मत शुरू करें')),
                )),
              ],
              if (quoteStatus == 'accepted' && quote['repair_started_at'] != null) ...[
                const SizedBox(height: 8),
                Text(AirwayText.tr('Repair started after payment confirmation.', 'भुगतान की पुष्टि के बाद मरम्मत शुरू हो गई है।'),
                    style: const TextStyle(color: Colors.green, fontWeight: FontWeight.w700, fontSize: 12)),
              ],
              if (quoteStatus == 'rejected' && quote['customer_response_note']?.toString().isNotEmpty == true) ...[
                const SizedBox(height: 8),
                Text(AirwayText.tr('Customer feedback: ${quote['customer_response_note']}', 'ग्राहक की प्रतिक्रिया: ${quote['customer_response_note']}'),
                    style: const TextStyle(color: Colors.deepOrange, fontSize: 12)),
              ],
            ],
            if (job.canSubmitQuote) ...[
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _isActionInProgress ? null : () => _submitInspectionQuote(job),
                  icon: const Icon(Icons.request_quote_outlined),
                  label: Text(
                    quoteStatus == 'rejected' || quoteStatus == 'expired'
                        ? 'Submit revised estimate'
                        : 'Prepare estimate',
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _submitInspectionQuote(WorkerAssignmentDetail job) async {
    final options = job.inspectionOptions;
    if (options.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(AirwayText.tr(
          'No repair rates are configured for this service yet. Contact AIRway support.',
          'इस सेवा के लिए मरम्मत की दरें अभी कॉन्फ़िगर नहीं हैं। AIRway सहायता से संपर्क करें।',
        )),
      ));
      return;
    }

    final selected = <int, int>{};
    final result = await showDialog<Map<int, int>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text(AirwayText.tr('Select inspection findings', 'निरीक्षण में मिली समस्याएँ चुनें')),
          content: SizedBox(
            width: double.maxFinite,
            height: 440,
            child: ListView(
              children: [
                Text(AirwayText.tr(
                  'Select the work and parts actually required. AIRway prices are fixed; you can only set quantities.',
                  'वास्तव में आवश्यक काम और पार्ट चुनें। AIRway की कीमत तय है; आप केवल मात्रा चुन सकते हैं।',
                ), style: TextStyle(color: WorkerLook.muted, fontSize: 12)),
                const SizedBox(height: 10),
                for (final option in options) ...[
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: selected.containsKey(option['id'] as int),
                    onChanged: (checked) => setDialogState(() {
                      final id = option['id'] as int;
                      if (checked == true) {
                        selected[id] = 1;
                      } else {
                        selected.remove(id);
                      }
                    }),
                    title: Text(option['title']?.toString() ?? ''),
                    subtitle: Text(
                      '${option['type']} • ₹${option['customer_price']}${(option['description']?.toString().isNotEmpty ?? false) ? ' • ${option['description']}' : ''}',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  if (selected.containsKey(option['id'] as int))
                    Padding(
                      padding: const EdgeInsets.only(left: 42, bottom: 8),
                      child: Row(children: [
                        Text(AirwayText.tr('Quantity', 'मात्रा')),
                        const SizedBox(width: 12),
                        DropdownButton<int>(
                          value: selected[option['id'] as int],
                          items: List.generate(10, (index) => DropdownMenuItem(
                            value: index + 1,
                            child: Text('${index + 1}'),
                          )),
                          onChanged: (value) => setDialogState(() {
                            if (value != null) selected[option['id'] as int] = value;
                          }),
                        ),
                      ]),
                    ),
                  const Divider(height: 8),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: Text(AirwayText.tr('Cancel', 'रद्द करें'))),
            FilledButton(
              onPressed: selected.isEmpty ? null : () => Navigator.pop(dialogContext, Map<int, int>.from(selected)),
              child: Text(AirwayText.tr('Send estimate', 'अनुमान भेजें')),
            ),
          ],
        ),
      ),
    );
    if (result == null || !mounted) return;

    setState(() => _isActionInProgress = true);
    try {
      await WorkerApi.submitInspectionQuote(
        job.assignmentId,
        items: result.entries.map((entry) => {
          'rate_id': entry.key,
          'quantity': entry.value,
        }).toList(),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(AirwayText.tr('Configured estimate sent directly to the customer.', 'कॉन्फ़िगर किया गया अनुमान सीधे ग्राहक को भेज दिया गया है।')),
      ));
      await _loadAssignedJob();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(AirwayText.tr('Could not submit estimate: $e', 'अनुमान भेजा नहीं जा सका: $e')),
        ));
      }
    } finally {
      if (mounted) setState(() => _isActionInProgress = false);
    }
  }

  Future<void> _startApprovedRepair(WorkerAssignmentDetail job) async {
    if (_isActionInProgress) return;
    setState(() => _isActionInProgress = true);
    try {
      await WorkerApi.startRepair(job.assignmentId);
      await _loadAssignedJob();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(AirwayText.tr('Payment verified. You can start the repair.', 'भुगतान सत्यापित हो गया। अब मरम्मत शुरू कर सकते हैं।')),
      ));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(AirwayText.tr('Repair cannot start yet: $e', 'मरम्मत अभी शुरू नहीं हो सकती: $e')),
        ));
      }
    } finally {
      if (mounted) setState(() => _isActionInProgress = false);
    }
  }


  Widget _buildEvidenceCard(WorkerAssignmentDetail job) {
    if (job.workEvidence.isEmpty && job.status != BookingStatus.inProgress) {
      return const SizedBox.shrink();
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(AirwayText.tr('Work photos', 'काम की फ़ोटो'), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            const SizedBox(height: 6),
            Text(AirwayText.tr('Capture the service condition before work and the completed result after work.', 'काम शुरू होने से पहले और पूरा होने के बाद सेवा की स्थिति की फ़ोटो लें।'),
                style: TextStyle(color: WorkerLook.muted, fontSize: 12)),
            for (final stage in ['before', 'after']) ...[
              const SizedBox(height: 12),
              Text(stage == 'before' ? AirwayText.tr('Before work', 'काम से पहले')
                  : AirwayText.tr('After work', 'काम के बाद'),
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 7),
              for (final evidence in job.workEvidence.where((row) => row['stage'] == stage))
                Padding(
                  padding: const EdgeInsets.only(bottom: 9),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (evidence['note']?.toString().isNotEmpty == true)
                        Text(evidence['note'].toString(), style: TextStyle(color: WorkerLook.muted, fontSize: 12)),
                      if (DateTime.tryParse(evidence['created_at']?.toString() ?? '') case final capturedAt?)
                        Padding(
                          padding: const EdgeInsets.only(top: 3, bottom: 5),
                          child: Text(
                            _formatDateTime(capturedAt.toLocal()),
                            style: TextStyle(color: WorkerLook.muted, fontSize: 11),
                          ),
                        ),
                      WorkerPhoto(evidence['photo_url']?.toString() ?? '',
                          headers: _photoHeaders ??= WorkerApi.getAuthHeaders()),
                    ],
                  ),
                ),
              if (job.status == BookingStatus.inProgress)
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: _isActionInProgress ? null : () => _addWorkEvidence(job, stage),
                    icon: const Icon(Icons.add_a_photo_outlined),
                    label: Text(stage == 'before' ? AirwayText.tr('Add before photo', 'पहले की फ़ोटो लें')
                        : AirwayText.tr('Add after photo', 'बाद की फ़ोटो लें')),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _addWorkEvidence(WorkerAssignmentDetail job, String stage) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: Text(AirwayText.tr('Protect customer privacy', 'ग्राहक की निजता सुरक्षित रखें')),
        content: Text(AirwayText.tr(
          'Photograph only the service area and work result. Do not capture people, private areas, documents, valuables or unrelated personal belongings. Ask permission before taking the photo.',
          'केवल सेवा वाले हिस्से और काम के नतीजे की फ़ोटो लें। लोगों, निजी जगहों, दस्तावेज़ों, कीमती सामान या असंबंधित निजी वस्तुओं की फ़ोटो न लें। फ़ोटो लेने से पहले अनुमति लें।',
        )),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(AirwayText.tr('Cancel', 'रद्द करें')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(AirwayText.tr('Open camera', 'कैमरा खोलें')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _isActionInProgress = true);
    try {
      final picked = await ImagePicker().pickImage(
        source: ImageSource.camera, imageQuality: 82, maxWidth: 1600, maxHeight: 1600,
      );
      if (picked == null || !mounted) return;
      await WorkerApi.uploadJobEvidence(
        job.assignmentId,
        stage: stage,
        photo: pickedFile(picked),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(stage == 'before'
            ? AirwayText.tr('Before-work photo saved.', 'काम से पहले की फ़ोटो सेव हुई।')
            : AirwayText.tr('After-work photo saved.', 'काम के बाद की फ़ोटो सेव हुई।')),
      ));
      await _loadAssignedJob();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AirwayText.tr('Could not upload work photo: $e', 'काम की फ़ोटो अपलोड नहीं हो सकी: $e'))));
      }
    } finally {
      if (mounted) setState(() => _isActionInProgress = false);
    }
  }

  Widget _buildActions(WorkerAssignmentDetail job) {
    final status = job.status;

    if (status == BookingStatus.assigned || status == BookingStatus.confirmed) {
      return SizedBox(
        width: double.infinity,
        child: FilledButton.icon(
          onPressed: _isActionInProgress
              ? null
                : _markJobArrived,
          icon: _isActionInProgress
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
                : const Icon(Icons.location_on_rounded),
            label: Text(_isActionInProgress
                ? AirwayText.tr('Saving arrival…', 'समय सहेज रहे हैं…')
                : AirwayText.tr("I've arrived", 'मैं पहुँच गया हूँ')),
        ),
      );
    }

    if (status == BookingStatus.inProgress) {
      final hold = extraWorkHold(job.extraWorkRequests);
      if (hold != null) {
        return OutlinedButton.icon(
          onPressed: _isActionInProgress ? null : _loadAssignedJob,
          icon: const Icon(Icons.refresh, semanticLabel: 'Refresh'),
          label: Text(hold == 'Waiting for customer approval'
              ? AirwayText.tr('Waiting for customer approval', 'ग्राहक की मंज़ूरी का इंतज़ार है')
              : AirwayText.tr('Waiting for online payment', 'ऑनलाइन भुगतान का इंतज़ार है'),
              textAlign: TextAlign.center),
        );
      }
      final ready = job.workEvidence.any((row) => row['stage'] == 'after');
      final t = AirwayText.tr;
      return FilledButton.icon(
        onPressed: _isActionInProgress ? null
            : ready ? _completeJob : () => _addWorkEvidence(job, 'after'),
        icon: _isActionInProgress
            ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
            : Icon(ready ? Icons.verified_outlined : Icons.add_a_photo_outlined),
        label: Text(_isActionInProgress ? t('Please wait…', 'कृपया रुकें…')
            : ready ? t('Request completion OTP', 'समाप्ति OTP माँगें')
            : t('Add completion photo', 'काम की फ़ोटो लें')),
      );
    }

    if (status == BookingStatus.completed) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Card(
            child: ListTile(
              leading: Icon(Icons.check_circle),
              title: Text(AirwayText.tr('Job Status', 'जॉब की स्थिति')),
              subtitle: Text(AirwayText.tr('This job has been completed', 'यह जॉब पूरी हो चुकी है')),
            ),
          ),
          const SizedBox(height: 8),
          if (_hasRatedCustomer)
            const Text(
              'Thank you. Your customer feedback has been recorded.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AirwayColors.success, fontWeight: FontWeight.w700),
            )
          else
            OutlinedButton.icon(
              onPressed: _isActionInProgress ? null : () => _rateCustomer(job),
              icon: const Icon(Icons.star_rounded),
              label: Text(AirwayText.tr('Rate customer', 'ग्राहक को रेट करें')),
            ),
        ],
      );
    }

    return Card(
      child: ListTile(
        leading: const Icon(Icons.info),
        title: Text(AirwayText.tr('Job Status', 'जॉब की स्थिति')),
        subtitle: Text(AirwayText.tr('Status: ${BookingStatus.display(status)}', 'स्थिति: ${BookingStatus.display(status)}')),
      ),
    );
  }

  Future<void> _rateCustomer(WorkerAssignmentDetail job) async {
    var selectedRating = 5;
    final commentController = TextEditingController();
    final result = await showDialog<({int rating, String comment})>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text(AirwayText.tr('Rate customer', 'ग्राहक को रेट करें')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(AirwayText.tr('Share your experience working with this customer.', 'इस ग्राहक के साथ काम करने का अपना अनुभव साझा करें।')),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: List.generate(5, (index) => IconButton(
                  onPressed: () => setDialogState(() => selectedRating = index + 1),
                  icon: Icon(
                    index < selectedRating ? Icons.star_rounded : Icons.star_outline_rounded,
                    color: const Color(0xFFFFB020),
                    size: 30,
                  ),
                )),
              ),
              TextField(
                controller: commentController,
                maxLength: 500,
                maxLines: 3,
                decoration: InputDecoration(
                  labelText: AirwayText.tr('Comment (optional)', 'टिप्पणी (वैकल्पिक)'),
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: Text(AirwayText.tr('Not now', 'अभी नहीं'))),
            FilledButton(
              onPressed: () => Navigator.pop(
                dialogContext,
                (rating: selectedRating, comment: commentController.text.trim()),
              ),
              child: Text(AirwayText.tr('Submit rating', 'रेटिंग भेजें')),
            ),
          ],
        ),
      ),
    );
    commentController.dispose();
    if (result == null || !mounted) return;
    setState(() => _isActionInProgress = true);
    try {
      await RatingApi.submitRating(
        bookingId: job.bookingId,
        rating: result.rating,
        ratingType: 'worker',
        comment: result.comment,
      );
      if (!mounted) return;
      setState(() => _hasRatedCustomer = true);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Customer rating submitted. Thank you.', 'ग्राहक की रेटिंग भेज दी गई। धन्यवाद।'))),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Could not submit rating: $e', 'रेटिंग भेजी नहीं जा सकी: $e'))),
      );
    } finally {
      if (mounted) setState(() => _isActionInProgress = false);
    }
  }

  String _formatDateTime(DateTime dt) =>
      DateFormat('dd MMM yyyy, hh:mm a').format(dt.toLocal());

  String _formatDateTimeIfNotNull(DateTime? dt) => dt == null
      ? AirwayText.tr('Not assigned', 'असाइन नहीं है') : _formatDateTime(dt);
}
