import 'dart:async';
import 'package:airway/core/widgets/airway_motion.dart';
import 'offer_highlights.dart';
import 'package:intl/intl.dart';
import 'package:flutter/material.dart';
import 'package:airway/features/worker/presentation/worker_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:airway/features/worker/data/worker_models.dart';
import 'package:airway/features/worker/data/worker_api.dart';
import 'package:airway/core/localization/airway_text.dart';

class JobOffersScreen extends StatefulWidget {
  const JobOffersScreen({super.key, this.focusOfferId});
  final int? focusOfferId;

  @override
  State<JobOffersScreen> createState() => _JobOffersScreenState();
}

class _JobOffersScreenState extends State<JobOffersScreen> with WidgetsBindingObserver {
  List<WorkerOffer> _offers = [];
  bool _loading = true;
  String? _error;
  int _actionInProgress = -1;
  Timer? _pollTimer;
  Timer? _countdownTimer;
  Future<Map<String, String>>? _photoHeaders;
  bool _fetching = false;
  int _page = 1;
  bool _hasMore = false;
  int _requestVersion = 0;

  void _startResponse(int id) {
    // A poll that started before the response cannot restore an old offer.
    _requestVersion++;
    _fetching = false;
    setState(() => _actionInProgress = id);
  }
  int _filter = 0;
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _focused = widget.focusOfferId != null;
    WidgetsBinding.instance.addObserver(this);
    _loadOffers();
    // Keep this route current even when it was already open before a customer
    // completed checkout. The dashboard's polling does not refresh this page.
    _pollTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (mounted && ModalRoute.of(context)?.isCurrent == true &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        _loadOffers(showLoader: false);
      }
    });
  }

  void _scheduleExpiry() {
    _countdownTimer?.cancel();
    final now = DateTime.now();
    final deadlines = _offers.where((offer) => offer.status == WorkerOffer.pending)
        .map((offer) => offer.expiresAt ?? offer.scheduledAt)
        .whereType<DateTime>().where((date) => date.isAfter(now)).toList()..sort();
    if (deadlines.isEmpty) return;
    _countdownTimer = Timer(deadlines.first.difference(now), () {
      if (!mounted) return;
      setState(_scheduleExpiry);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted && ModalRoute.of(context)?.isCurrent == true) {
      setState(_scheduleExpiry);
      _loadOffers(showLoader: false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pollTimer?.cancel();
    _countdownTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadOffers({bool showLoader = true, int? page}) async {
    if (_fetching || (!showLoader && _actionInProgress != -1)) return;
    final version = ++_requestVersion;
    _fetching = true;
    if (mounted) {
      setState(() {
        if (showLoader) _loading = true;
        if (showLoader) _error = null;
      });
    }
    try {
      final target = page ?? _page;
      final result = await WorkerApi.getJobOfferPage(
        page: target, focusOfferId: _focused ? widget.focusOfferId : null,
      );
      if (mounted && version == _requestVersion) {
        setState(() {
          _error = null;
          _page = target;
          _hasMore = result.hasMore;
          _offers = result.offers;
          _scheduleExpiry();
        });
      }
    } catch (_) {
      if (mounted && version == _requestVersion) {
        setState(() {
          _error = AirwayText.tr('Could not refresh requests. Check your connection and retry.',
              'रिक्वेस्ट नहीं मिलीं। इंटरनेट जाँचें और फिर कोशिश करें।');
        });
      }
    } finally {
      if (version == _requestVersion) {
        _fetching = false;
        if (mounted && showLoader) setState(() => _loading = false);
      }
    }
  }

  Future<void> _refresh() async {
    if (_actionInProgress != -1) return;
    _photoHeaders = null;
    await _loadOffers(showLoader: _offers.isEmpty);
  }

  Future<void> _goOnline(WorkerOffer offer) async {
    if (_actionInProgress != -1 || offer.currentStatus != WorkerOffer.pending) return;
    _startResponse(offer.id);
    try {
      await WorkerApi.updateOnlineStatus(true);
      if (mounted) await _loadOffers();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(AirwayText.tr('Could not go online. Check your connection and availability.',
            'ऑनलाइन नहीं हो सके। इंटरनेट और उपलब्धता जाँचें।')),
      ));
    } finally {
      if (mounted) setState(() => _actionInProgress = -1);
    }
  }

  Future<void> _viewJob(WorkerOffer offer) async {
    if (_actionInProgress != -1) return;
    _startResponse(offer.id);
    try {
      final jobs = await WorkerApi.getAssignedJobs();
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      final job = jobs.where((row) => row['booking_id'] == offer.bookingId).firstOrNull;
      final id = job?['id'];
      if (id is int) {
        Navigator.of(context).pop(id);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
          AirwayText.tr('This job is no longer assigned to you.', 'यह काम अब आपको नहीं सौंपा गया है।'))));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
          AirwayText.tr('Could not open this job. Please retry.', 'काम नहीं खुल सका। फिर कोशिश करें।'))));
      }
    } finally {
      if (mounted) setState(() => _actionInProgress = -1);
    }
  }

  Future<void> _acceptOffer(WorkerOffer offer) async {
    if (_actionInProgress != -1 || offer.currentStatus != WorkerOffer.pending ||
        !offer.canAccept || offer.workerPayout == null) {
      return;
    }
    final offerId = offer.id;
    _startResponse(offerId);
    try {
      final assignmentId = await WorkerApi.acceptOffer(offerId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AirwayText.tr('Offer accepted!', 'ऑफ़र स्वीकार कर लिया गया!'))),
        );
        if (ModalRoute.of(context)?.isCurrent == true) {
          Navigator.of(context).pop(assignmentId);
        } else {
          await _loadOffers();
        }
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AirwayText.tr('Could not confirm. Check Jobs before trying again.', 'पुष्टि नहीं हुई। फिर कोशिश करने से पहले काम देखें।'))),
        );
      }
    } finally {
      if (mounted) setState(() => _actionInProgress = -1);
    }
  }

  Future<void> _declineOffer(WorkerOffer offer) async {
    if (_actionInProgress != -1 || !offer.canDecline ||
        offer.currentStatus != WorkerOffer.pending) {
      return;
    }
    final offerId = offer.id;
    _startResponse(offerId);
    try {
      await WorkerApi.declineOffer(offerId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AirwayText.tr('Offer declined', 'ऑफ़र अस्वीकार कर दिया गया'))),
        );
        setState(() {
          _focused = false;
          _offers = _offers.where((item) => item.id != offer.id).toList();
        });
        await _loadOffers();
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AirwayText.tr('Could not confirm. Refresh requests to check.', 'पुष्टि नहीं हुई। रिक्वेस्ट रीफ़्रेश करें।'))),
        );
      }
    } finally {
      if (mounted) setState(() => _actionInProgress = -1);
    }
  }

  @override
  Widget build(BuildContext context) {
    return WorkerPage(
      appBar: AppBar(
        title: Text(AirwayText.tr('Job offers', 'जॉब ऑफ़र')),
        actions: [
          IconButton(
            onPressed: _loading || _actionInProgress != -1 ? null : _refresh,
            tooltip: AirwayText.tr('Refresh offers', 'ऑफ़र रीफ़्रेश करें'),
            icon: const Icon(Icons.refresh_rounded, size: 21),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: _buildBody(),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) return const AirSkeleton();

    if (_error != null) return WorkerRetry(title: _error!, onRetry: () => _loadOffers(page: 1));

    final t = AirwayText.tr;
    final groups = <List<WorkerOffer>>[[], [], []];
    for (final offer in _offers) {
      final group = switch (offer.currentStatus) {
        WorkerOffer.pending => 0,
        WorkerOffer.accepted => 1,
        _ => 2,
      };
      groups[group].add(offer);
    }
    int deadline(WorkerOffer offer) =>
        (offer.expiresAt ?? offer.scheduledAt)?.millisecondsSinceEpoch ?? 8640000000000000;
    groups.first.sort((a, b) => deadline(a).compareTo(deadline(b)));
    final labels = [t('New', 'नई'), t('Accepted', 'स्वीकृत'), t('Past', 'पुरानी')];
    final visible = _focused
        ? _offers.where((o) => o.id == widget.focusOfferId).toList()
        : groups[_filter];
    final paged = !_focused && (_hasMore || _page > 1);
    final entries = visible.isEmpty ? 1 : visible.length;
    return ListView.builder(
      key: ValueKey('$_focused-$_filter-$_page'),
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      itemCount: entries + 1 + (paged ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _focused
                ? Align(alignment: Alignment.centerLeft, child: TextButton.icon(
                    onPressed: () => setState(() => _focused = false),
                    icon: const Icon(Icons.list_alt_rounded),
                    label: Text(t('All requests', 'सभी अनुरोध')),
                  ))
                : WorkerFilters(
                    selected: _filter,
                    labels: [for (var i = 0; i < labels.length; i++) '${labels[i]}  ${groups[i].length}'],
                    onChange: (i) => setState(() => _filter = i),
                  ),
          );
        }
        if (index > entries) {
          return Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            IconButton(
              tooltip: t('Previous page', 'पिछला पेज'),
              onPressed: _page <= 1 || _actionInProgress != -1 ? null : () => _loadOffers(page: _page - 1),
              icon: const Icon(Icons.chevron_left_rounded),
            ),
            Flexible(child: Text(t('Page $_page', 'पेज $_page'), style: WorkerLook.small)),
            IconButton(
              tooltip: t('Next page', 'अगला पेज'),
              onPressed: !_hasMore || _actionInProgress != -1 ? null : () => _loadOffers(page: _page + 1),
              icon: const Icon(Icons.chevron_right_rounded),
            ),
          ]);
        }
        if (visible.isEmpty) {
          return WorkerIntro(
            Icons.inbox_outlined,
            _focused ? t('Request unavailable', 'यह अनुरोध उपलब्ध नहीं है')
                : paged ? t('No matches on this page', 'इस पेज पर कोई मेल नहीं मिला')
                : [t('No new requests', 'नई रिक्वेस्ट नहीं है'), t('No accepted requests', 'कोई स्वीकृत रिक्वेस्ट नहीं है'),
                    t('No past requests', 'पुरानी रिक्वेस्ट नहीं है')][_filter],
            paged ? t('Use the arrows below to see other requests.', 'और रिक्वेस्ट देखने के लिए नीचे के तीर दबाएँ।')
                : t('Pull down to refresh or check another tab.', 'अपडेट के लिए नीचे खींचें या दूसरा टैब देखें।'),
          );
        }
        return _buildOfferCard(visible[index - 1]);
      },
    );
  }

  Widget _buildOfferCard(WorkerOffer offer) {
    final inProgress = _actionInProgress == offer.id;
    final pending = offer.currentStatus == WorkerOffer.pending;
    final serviceName = offer.serviceTitle?.trim().isNotEmpty == true
        ? offer.serviceTitle!.trim()
        : AirwayText.tr('AIRway service', 'AIRway सेवा');
    final address = offer.serviceAddress?.trim() ?? '';
    final statusLabel = switch (offer.currentStatus) {
      WorkerOffer.accepted => AirwayText.tr('Accepted', 'स्वीकृत'),
      WorkerOffer.declined => AirwayText.tr('Declined', 'अस्वीकृत'),
      WorkerOffer.expired => AirwayText.tr('Expired', 'समय समाप्त'),
      WorkerOffer.withdrawn when offer.cancelled => AirwayText.tr('Cancelled', 'रद्द'),
      WorkerOffer.withdrawn => AirwayText.tr('No longer available', 'अब उपलब्ध नहीं'),
      _ => offer.alertCount > 1 ? AirwayText.tr('Reminder', 'रिमाइंडर')
          : AirwayText.tr('New request', 'नई रिक्वेस्ट'),
    };
    final deadline = offer.expiresAt ?? offer.scheduledAt;
    final t = AirwayText.tr;
    final ratingCount = offer.customerReputation['customer_rating_count'] as num? ?? 0;
    return Container(
      key: ValueKey(offer.id),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white, borderRadius: WorkerLook.corners,
        border: Border.all(color: WorkerLook.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          WorkerServiceHeading(
            title: serviceName, image: offer.serviceImageUrl, variant: offer.variantTitle,
            reference: '${t('Booking', 'बुकिंग')} #${offer.bookingId}',
            badge: WorkerTag(statusLabel, color: pending ? WorkerLook.amber
                : offer.currentStatus == WorkerOffer.accepted ? WorkerLook.green : WorkerLook.muted),
          ),
          if (pending)
            Padding(padding: const EdgeInsets.symmetric(vertical: 10), child: OfferHighlights(offer, animate: true))
          else if (!offer.cancelled)
          Container(
            margin: const EdgeInsets.symmetric(vertical: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: WorkerLook.soft, borderRadius: BorderRadius.circular(12)),
            child: JobPay(offer.workerPayout?.toStringAsFixed(2),
              label: offer.orderServices.length > 1
                  ? t('Pay for all services', 'सभी सेवाओं की कमाई')
                  : t('Service pay', 'काम की कमाई')),
          ),
          if (pending && offer.workerPayout == null)
            Text(t('You can accept once AIRway sets the payout.', 'कमाई तय होने के बाद आप अनुरोध स्वीकार कर सकते हैं।'), style: WorkerLook.small),
          _infoLine(Icons.calendar_month_outlined, offer.scheduledAt == null
              ? t('Schedule to be confirmed', 'समय की पुष्टि बाकी है')
              : _formatDateTime(offer.scheduledAt!)),
          if (pending && deadline != null) WorkerOfferClock(deadline: deadline),
          if (address.isNotEmpty) ...[
            const SizedBox(height: 8),
            WorkerInfo(Icons.location_on_outlined, address),
            Padding(
                padding: const EdgeInsets.only(top: 8),
                child: OutlinedButton.icon(
                  onPressed: () => _openMap(offer),
                  icon: const Icon(Icons.directions_rounded),
                label: Text(t('Open map', 'मैप खोलें')),
                ),
              ),
          ] else if (pending) ...[
            const SizedBox(height: 8),
            _infoLine(Icons.lock_outline_rounded, AirwayText.tr('Exact customer address is shared after you accept.', 'ग्राहक का पूरा पता स्वीकार करने के बाद दिखेगा।')),
          ],
          const Divider(height: 24),
          _infoLine(Icons.timer_outlined, t('${offer.expectedDurationMinutes} min estimated', 'लगभग ${offer.expectedDurationMinutes} मिनट')),
          if (offer.serviceMaterialRequirements.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(AirwayText.tr('Materials & tools to bring', 'साथ लाने वाली सामग्री और उपकरण'), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            for (final item in offer.serviceMaterialRequirements)
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Text('• $item', style: TextStyle(fontSize: 13, color: WorkerLook.muted)),
              ),
          ],
          if (offer.quantity > 1) ...[
            const SizedBox(height: 8),
            _infoLine(Icons.format_list_numbered_rounded, 'Quantity: ${offer.quantity}'),
          ],
          if (offer.orderServices.length > 1 && pending)
            _infoLine(Icons.list_alt_outlined, t('${offer.orderServices.length} services in this appointment',
                'इस अपॉइंटमेंट में ${offer.orderServices.length} सेवाएँ')),
          if (offer.orderServices.length > 1)
            ExpansionTile(
              initiallyExpanded: !pending,
              tilePadding: EdgeInsets.zero,
              expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
              title: Text(t('Services in this appointment', 'इस अपॉइंटमेंट की सेवाएँ'), style: WorkerLook.title),
              children: offer.orderServices.map((service) => Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('• ${service['service_title'] ?? 'Service'}${service['variant_title'] == null ? '' : ' — ${service['variant_title']}'}', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                  if (service['service_description']?.toString().trim().isNotEmpty == true)
                    Padding(padding: const EdgeInsets.only(left: 12, top: 3), child: Text(service['service_description'].toString(), style: TextStyle(fontSize: 13, color: WorkerLook.muted, height: 1.35))),
                  if ((service['material_requirements'] as List? ?? []).isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(left: 12, top: 4),
                      child: Text(
                        'Bring: ${(service['material_requirements'] as List).map((item) => item.toString()).join(', ')}',
                        style: TextStyle(fontSize: 13, color: WorkerLook.muted),
                      ),
                    ),
                  if (service['service_image_url']?.toString().isNotEmpty == true)
                    Padding(padding: const EdgeInsets.only(left: 12, top: 5), child: ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.network(service['service_image_url'].toString(), height: 90, width: 140, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const SizedBox.shrink()))),
                ]),
              )).toList(),
          ),
          if ((!pending && offer.customerName?.trim().isNotEmpty == true) || ratingCount > 0 ||
              offer.serviceDescription?.trim().isNotEmpty == true || offer.customerIssuePhotoUrl?.isNotEmpty == true ||
              offer.bookingNotes?.trim().isNotEmpty == true || offer.customerAnswers.isNotEmpty ||
              offer.formResponses.isNotEmpty || offer.addons.isNotEmpty)
            ExpansionTile(
              title: Text(t('Customer & job details', 'ग्राहक और काम की जानकारी'), style: WorkerLook.title),
              tilePadding: EdgeInsets.zero,
              expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (ratingCount > 0) ...[
                  WorkerInfo(Icons.star_outline_rounded, '${offer.customerReputation['customer_rating_average']}/5 ($ratingCount)'),
                  for (final comment in (offer.customerReputation['customer_rating_comments'] as List? ?? []).take(2))
                    WorkerInfo(Icons.comment_outlined, comment.toString()),
                ],
                if (!pending && offer.customerName?.trim().isNotEmpty == true)
                  _infoLine(Icons.person_outline_rounded, offer.customerName!),
                if (offer.serviceDescription?.trim().isNotEmpty == true) ...[
                  const SizedBox(height: 12),
                  Text(AirwayText.tr('What you need to do', 'आपको क्या काम करना है'), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                  const SizedBox(height: 5),
                  Text(offer.serviceDescription!, style: const TextStyle(fontSize: 13, height: 1.45)),
                ],
                if (offer.customerIssuePhotoUrl?.isNotEmpty == true) ...[
                  const SizedBox(height: 12),
                  Text(AirwayText.tr('Customer reference photo', 'ग्राहक की भेजी फोटो'), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                  const SizedBox(height: 6),
                  WorkerPhoto(offer.customerIssuePhotoUrl!, height: 180,
                      headers: _photoHeaders ??= WorkerApi.getAuthHeaders()),
                ],
                if (offer.bookingNotes?.trim().isNotEmpty == true) ...[
                  const SizedBox(height: 10),
                  WorkerInfo(Icons.notes_rounded, '${t('Customer instructions', 'ग्राहक के निर्देश')} · ${offer.bookingNotes}'),
                ],
                if (offer.customerAnswers.isNotEmpty || offer.formResponses.isNotEmpty || offer.addons.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    childrenPadding: const EdgeInsets.only(bottom: 8),
                    title: Text(AirwayText.tr('Service details & customer answers', 'सेवा विवरण और ग्राहक के जवाब'), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                    children: [
                      for (final entry in offer.customerAnswers.entries)
                        Align(alignment: Alignment.centerLeft, child: Padding(padding: const EdgeInsets.only(bottom: 5), child: Text(workerCustomerAnswerLabel(entry.key, entry.value), style: const TextStyle(fontSize: 13)))),
                      for (final answer in offer.formResponses) ...[
                        Align(alignment: Alignment.centerLeft, child: Padding(padding: const EdgeInsets.only(bottom: 5), child: Text('${answer['field_label'] ?? answer['label'] ?? answer['key']}: ${answer['value']}', style: const TextStyle(fontSize: 13)))),
                        if (answer['photo_url']?.toString().isNotEmpty == true)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: WorkerPhoto(answer['photo_url'].toString(),
                                headers: _photoHeaders ??= WorkerApi.getAuthHeaders()),
                          ),
                      ],
                      if (offer.addons.isNotEmpty)
                        Align(alignment: Alignment.centerLeft, child: Text('Add-ons: ${offer.addons.map((addon) => addon['title']).join(', ')}', style: const TextStyle(fontSize: 13))),
                    ],
                  ),
                ],
              ],
            ),
          if (pending) ...[
            const SizedBox(height: 14),
            if (inProgress)
              const Center(child: CircularProgressIndicator())
            else
              WorkerActions(
                secondary: offer.canDecline ? OutlinedButton(
                  onPressed: _actionInProgress == -1 ? () => _declineOffer(offer) : null,
                  child: Text(t('Decline', 'मना करें')),
                ) : null,
                primary: offer.requiresOnline ? FilledButton(
                  onPressed: _actionInProgress == -1 ? () => _goOnline(offer) : null,
                  child: Text(t('Go online to accept', 'स्वीकारने के लिए ऑनलाइन हों'),
                      textAlign: TextAlign.center),
                ) : FilledButton(
                  onPressed: _actionInProgress == -1 && offer.canAccept && offer.workerPayout != null
                      ? () => _acceptOffer(offer) : null,
                  child: Text(offer.workerPayout == null
                      ? t('Payout not set', 'कमाई तय नहीं')
                      : t('Accept request', 'रिक्वेस्ट स्वीकार करें'), textAlign: TextAlign.center),
                ),
              ),
          ],
          if (offer.currentStatus == WorkerOffer.accepted)
            Padding(padding: const EdgeInsets.only(top: 12), child: TextButton.icon(
              onPressed: _actionInProgress == -1 ? () => _viewJob(offer) : null,
              icon: const Icon(Icons.work_outline_rounded),
              label: Text(t('View job', 'काम देखें')),
            )),

        ],
      ),
    );
  }

  Future<void> _openMap(WorkerOffer offer) async {
    final latitude = offer.addressLatitude;
    final longitude = offer.addressLongitude;
    final query = latitude != null && longitude != null
        ? '$latitude,$longitude'
        : (offer.serviceAddress?.trim() ?? '');
    if (query.isEmpty) return;
    final uri = Uri.https('www.google.com', '/maps/search/', {'api': '1', 'query': query});
    final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Could not open Maps on this device.', 'इस डिवाइस पर Maps नहीं खुल सका।'))),
      );
    }
  }

  Widget _infoLine(IconData icon, String value, {int? maxLines}) =>
      WorkerInfo(icon, value, lines: maxLines);

  String _formatDateTime(DateTime time) {
    final local = time.toLocal();
    return '${DateFormat('EEE, d MMM y').format(local)} · ${TimeOfDay.fromDateTime(local).format(context)}';
  }
}