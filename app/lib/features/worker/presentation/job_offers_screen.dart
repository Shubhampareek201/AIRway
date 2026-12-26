import 'dart:async';
import 'package:flutter/material.dart';
import 'package:airway/features/worker/presentation/worker_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:airway/core/theme/airway_colors.dart';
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
  int _filter = 0;
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _focused = widget.focusOfferId != null;
    WidgetsBinding.instance.addObserver(this);
    _loadOffers();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && (_focused || _filter == 0) &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
          _offers.any((offer) => offer.status == WorkerOffer.pending)) {
        setState(() {});
      }
    });
    // Keep this route current even when it was already open before a customer
    // completed checkout. The dashboard's polling does not refresh this page.
    _pollTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (mounted && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        _loadOffers(showLoader: false);
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _loadOffers(showLoader: false);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pollTimer?.cancel();
    _countdownTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadOffers({bool showLoader = true}) async {
    if (_fetching) return;
    _fetching = true;
    if (mounted) {
      setState(() {
        if (showLoader) _loading = true;
        _error = null;
      });
    }
    try {
      final offers = await WorkerApi.getJobOffers();
      if (mounted && (_actionInProgress == -1 || showLoader)) {
        setState(() {
          _offers = offers;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = '${AirwayText.tr('Could not load job offers.', 'जॉब ऑफ़र लोड नहीं हो सके।')}\n${e.toString().replaceFirst('Exception: ', '')}';
        });
      }
    } finally {
      _fetching = false;
      if (mounted && showLoader) setState(() { _loading = false; });
    }
  }

  Future<void> _refresh() async {
    _photoHeaders = null;
    await _loadOffers();
  }

  Future<void> _acceptOffer(WorkerOffer offer) async {
    if (_actionInProgress != -1 || offer.currentStatus != WorkerOffer.pending ||
        !offer.canAccept || offer.workerPayout == null) return;
    final offerId = offer.id;
    setState(() => _actionInProgress = offerId);
    try {
      await WorkerApi.acceptOffer(offerId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AirwayText.tr('Offer accepted!', 'ऑफ़र स्वीकार कर लिया गया!'))),
        );
        if (ModalRoute.of(context)?.isCurrent == true) {
          Navigator.of(context).pop(offer);
        } else {
          await _loadOffers();
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AirwayText.tr('Failed to accept: $e', 'ऑफ़र स्वीकार नहीं हुआ: $e'))),
        );
      }
    } finally {
      if (mounted) setState(() => _actionInProgress = -1);
    }
  }

  Future<void> _declineOffer(WorkerOffer offer) async {
    if (_actionInProgress != -1 || !offer.canDecline ||
        offer.currentStatus != WorkerOffer.pending) return;
    final offerId = offer.id;
    setState(() => _actionInProgress = offerId);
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
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AirwayText.tr('Failed to decline: $e', 'ऑफ़र अस्वीकार नहीं हुआ: $e'))),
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
        title: Text(AirwayText.tr('Job Offers', 'जॉब ऑफ़र')),
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: _buildBody(),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) return const Center(child: CircularProgressIndicator());

    if (_error != null) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(24),
        children: [
          const SizedBox(height: 70),
          const Icon(Icons.cloud_off_rounded, size: 48, color: AirwayColors.error),
          const SizedBox(height: 16),
          Text(_error!, textAlign: TextAlign.center),
          const SizedBox(height: 16),
          Center(child: FilledButton.icon(onPressed: _refresh, icon: const Icon(Icons.refresh), label: Text(AirwayText.tr('Retry', 'फिर कोशिश करें')))),
        ],
      );
    }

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
    final labels = [t('New', 'नई'), t('Accepted', 'स्वीकृत'), t('Past', 'पुरानी')];
    final visible = _focused
        ? _offers.where((o) => o.id == widget.focusOfferId).toList()
        : groups[_filter];
    return ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      itemCount: visible.isEmpty ? 2 : visible.length + 1,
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
                : Wrap(spacing: 6, children: [
                    for (var i = 0; i < labels.length; i++)
                      ChoiceChip(
                        label: Text('${labels[i]} (${groups[i].length})'),
                        selected: _filter == i, showCheckmark: false,
                        onSelected: (_) => setState(() => _filter = i),
                      ),
                  ]),
          );
        }
        if (visible.isEmpty) {
          return WorkerIntro(
            Icons.inbox_outlined,
            _focused ? t('Request unavailable', 'यह अनुरोध उपलब्ध नहीं है')
                : t('No requests here', 'यहाँ कोई अनुरोध नहीं है'),
            t('Pull down to refresh or check another tab.', 'अपडेट के लिए नीचे खींचें या दूसरा टैब देखें।'),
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
        : 'AIRway service';
    final address = offer.serviceAddress?.trim() ?? '';
    final statusLabel = switch (offer.currentStatus) {
      WorkerOffer.accepted => AirwayText.tr('Accepted', 'स्वीकृत'),
      WorkerOffer.declined => AirwayText.tr('Declined', 'अस्वीकृत'),
      WorkerOffer.expired => AirwayText.tr('Expired', 'समय समाप्त'),
      WorkerOffer.withdrawn => AirwayText.tr('No longer available', 'अब उपलब्ध नहीं'),
      _ => AirwayText.tr('New request', 'नई रिक्वेस्ट'),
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
          Container(
            margin: const EdgeInsets.symmetric(vertical: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: WorkerLook.soft, borderRadius: BorderRadius.circular(12)),
            child: WorkerAmounts(t('Payout after completion', 'काम के बाद कमाई'),
              offer.workerPayout == null ? t('Not set', 'तय नहीं है') : '₹${offer.workerPayout!.toStringAsFixed(2)}'),
          ),
          if (pending && offer.workerPayout == null)
            Text(t('You can accept once AIRway sets the payout.', 'कमाई तय होने के बाद आप अनुरोध स्वीकार कर सकते हैं।'), style: WorkerLook.small),
          if (ratingCount > 0) ...[
            WorkerInfo(Icons.star_outline_rounded, '${offer.customerReputation['customer_rating_average']}/5 ($ratingCount)'),
            for (final comment in (offer.customerReputation['customer_rating_comments'] as List? ?? []).take(2))
              WorkerInfo(Icons.comment_outlined, comment.toString()),
          ],
          if (offer.customerName?.trim().isNotEmpty == true)
            _infoLine(Icons.person_outline_rounded, offer.customerName!),
          _infoLine(Icons.calendar_month_outlined, offer.scheduledAt == null
              ? t('Schedule to be confirmed', 'समय की पुष्टि बाकी है')
              : _formatDateTime(offer.scheduledAt!)),
          if (pending && deadline != null)
            _infoLine(Icons.timer_outlined, '${t('Time left', 'बाकी समय')} · ${_offerExpiryLabel(deadline)}'),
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
            FutureBuilder<Map<String, String>>(
              future: _photoHeaders ??= WorkerApi.getAuthHeaders(),
              builder: (context, snapshot) {
                if (snapshot.hasError) return Text(t('Photo unavailable', 'फ़ोटो उपलब्ध नहीं है'));
                if (!snapshot.hasData) return const Center(child: CircularProgressIndicator(strokeWidth: 2));
                return ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Image.network(
                    offer.customerIssuePhotoUrl!,
                    headers: snapshot.data,
                    width: double.infinity,
                    height: 180,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => Text(AirwayText.tr('Photo could not be loaded.', 'फोटो लोड नहीं हो सकी।')),
                  ),
                );
              },
            ),
          ],
          const Divider(height: 24),
          _infoLine(Icons.timer_outlined, t('${offer.expectedDurationMinutes} min estimated', 'लगभग ${offer.expectedDurationMinutes} मिनट')),
          if (offer.serviceMaterialRequirements.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(AirwayText.tr('Materials & tools to bring', 'साथ लाने वाली सामग्री और उपकरण'), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            for (final item in offer.serviceMaterialRequirements)
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Text('• $item', style: TextStyle(fontSize: 12, color: WorkerLook.muted)),
              ),
          ],
          if (offer.quantity > 1) ...[
            const SizedBox(height: 8),
            _infoLine(Icons.format_list_numbered_rounded, 'Quantity: ${offer.quantity}'),
          ],
          if (offer.orderServices.length > 1) ...[
            const SizedBox(height: 10),
            Text(AirwayText.tr('Services in this appointment', 'इस अपॉइंटमेंट की सेवाएँ'), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            ...offer.orderServices.map((service) => Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('• ${service['service_title'] ?? 'Service'}${service['variant_title'] == null ? '' : ' — ${service['variant_title']}'}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                if (service['service_description']?.toString().trim().isNotEmpty == true)
                  Padding(padding: const EdgeInsets.only(left: 12, top: 3), child: Text(service['service_description'].toString(), style: TextStyle(fontSize: 11, color: WorkerLook.muted, height: 1.35))),
                if ((service['material_requirements'] as List? ?? []).isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 12, top: 4),
                    child: Text(
                      'Bring: ${(service['material_requirements'] as List).map((item) => item.toString()).join(', ')}',
                      style: TextStyle(fontSize: 11, color: WorkerLook.muted),
                    ),
                  ),
                if (service['service_image_url']?.toString().isNotEmpty == true)
                  Padding(padding: const EdgeInsets.only(left: 12, top: 5), child: ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.network(service['service_image_url'].toString(), height: 90, width: 140, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const SizedBox.shrink()))),
              ]),
            )),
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
                  Align(alignment: Alignment.centerLeft, child: Padding(padding: const EdgeInsets.only(bottom: 5), child: Text(workerCustomerAnswerLabel(entry.key, entry.value), style: const TextStyle(fontSize: 12)))),
                for (final answer in offer.formResponses) ...[
                  Align(alignment: Alignment.centerLeft, child: Padding(padding: const EdgeInsets.only(bottom: 5), child: Text('${answer['field_label'] ?? answer['label'] ?? answer['key']}: ${answer['value']}', style: const TextStyle(fontSize: 12)))),
                  if (answer['photo_url']?.toString().isNotEmpty == true)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: FutureBuilder<Map<String, String>>(
                        future: _photoHeaders ??= WorkerApi.getAuthHeaders(),
                        builder: (context, snapshot) {
                          if (snapshot.hasError) return Text(t('Photo unavailable', 'फ़ोटो उपलब्ध नहीं है'));
                          if (!snapshot.hasData) return const Center(child: CircularProgressIndicator(strokeWidth: 2));
                          return ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: Image.network(answer['photo_url'].toString(), headers: snapshot.data, height: 150, width: double.infinity, fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) => Text(AirwayText.tr('Attached photo could not be loaded.', 'संलग्न फोटो लोड नहीं हो सकी।'))),
                          );
                        },
                      ),
                    ),
                ],
                if (offer.addons.isNotEmpty)
                  Align(alignment: Alignment.centerLeft, child: Text('Add-ons: ${offer.addons.map((addon) => addon['title']).join(', ')}', style: const TextStyle(fontSize: 12))),
              ],
            ),
          ],
          if (offer.currentStatus == WorkerOffer.accepted)
            Padding(padding: const EdgeInsets.only(top: 12), child: TextButton.icon(
              onPressed: () => Navigator.of(context).pop(offer),
              icon: const Icon(Icons.work_outline_rounded),
              label: Text(t('View job', 'काम देखें')),
            )),
          if (pending) ...[
            const SizedBox(height: 14),
            if (inProgress)
              const Center(child: CircularProgressIndicator())
            else
              Row(
                children: [
                  if (offer.canDecline)
                    Expanded(child: OutlinedButton(
                  onPressed: _actionInProgress == -1 ? () => _declineOffer(offer) : null,
                      style: OutlinedButton.styleFrom(foregroundColor: AirwayColors.error, side: const BorderSide(color: AirwayColors.error), minimumSize: const Size.fromHeight(48)),
                      child: Text(AirwayText.tr('Decline', 'मना करें')),
                    )),
                if (offer.canDecline) const SizedBox(width: 10),
                  Expanded(flex: 2, child: FilledButton.icon(
                  onPressed: _actionInProgress == -1 && offer.canAccept && offer.workerPayout != null
                      ? () => _acceptOffer(offer) : null,
                    icon: const Icon(Icons.check_circle_outline_rounded),
                    label: Text(offer.workerPayout == null
                        ? AirwayText.tr('Payout not set', 'कमाई तय नहीं')
                        : AirwayText.tr('Accept request', 'रिक्वेस्ट स्वीकार करें')),
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                  )),
                ],
              ),
          ],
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

  String _offerExpiryLabel(DateTime expiresAt) {
    final remaining = expiresAt.toLocal().difference(DateTime.now());
    if (remaining.inSeconds <= 0) return 'Service time reached';
    final days = remaining.inDays;
    final hours = remaining.inHours.remainder(24).toString().padLeft(2, '0');
    final minutes = remaining.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = remaining.inSeconds.remainder(60).toString().padLeft(2, '0');
    return days > 0 ? '${days}d ${hours}h ${minutes}m' : '${hours}:${minutes}:${seconds}';
  }

  String _formatDateTime(DateTime time) {
    final dt = time.toLocal();
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    final d = dt.day.toString();
    final mo = dt.month.toString().padLeft(2, '0');
    return '$d/$mo/${dt.year} $h:$m';
  }
}