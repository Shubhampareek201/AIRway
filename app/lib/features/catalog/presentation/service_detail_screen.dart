import 'package:airway/core/widgets/airway_motion.dart';
import 'package:airway/core/widgets/customer_ui.dart';
import 'service_selection.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:airway/features/booking/presentation/customer_cart_screen.dart';
import 'package:airway/features/booking/presentation/customer_cart_badge.dart';
import 'package:airway/features/catalog/data/catalog_api.dart';
import 'package:airway/features/catalog/data/catalog_models.dart';
import 'package:airway/features/catalog/data/catalog_image_resolver.dart';
import 'package:airway/features/favorites/data/favorite_api.dart';
import 'package:airway/core/localization/airway_text.dart';

typedef ServiceVisit = ({
  int addressId,
  Service service,
  Map<String, dynamic> answers,
});

class _Ui {
  static const violet = Color(0xFF315C46);
  static const ink = Color(0xFF1E2923);
  static const sub = Color(0xFF748078);
  static const bg = Color(0xFFFFFFFF);
}

class ServiceDetailScreen extends StatefulWidget {
  // All catalogue entry points use this route. Only the signed-in Home
  // instance keeps a short history. This stream does not retain past visits.
  static final _visits = StreamController<ServiceVisit>.broadcast();
  static Stream<ServiceVisit> get visits => _visits.stream;

  final int serviceId;
  final int? addressId;
  final Map<String, dynamic> initialAnswers;
  final bool openElectricalAddOnLoad;
  final Service? initialService;

  const ServiceDetailScreen({
    super.key,
    required this.serviceId,
    this.addressId,
    this.initialAnswers = const {},
    this.openElectricalAddOnLoad = false,
    this.initialService,
  });

  @override
  State<ServiceDetailScreen> createState() => _ServiceDetailScreenState();
}

class _ServiceDetailScreenState extends State<ServiceDetailScreen> with ServiceSelection<ServiceDetailScreen> {
  @override
  Map<String, dynamic> get selectionAnswers => widget.initialAnswers;
  int _photo = 0;
  Service? _service;
  bool _loading = true;
  String? _error;
  bool _electricalPopupStarted = false;
  int? _favoriteId;
  bool _favoriteSaving = false;
  int _favoriteVersion = 0;
  bool _visitReported = false;

  @override
  void initState() {
    super.initState();
    if (widget.initialService != null) {
      _service = widget.initialService;
      _loading = false;
      _loadFavoriteState(widget.serviceId);
      if (widget.openElectricalAddOnLoad) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_electricalPopupStarted) {
            _electricalPopupStarted = true;
            _addElectricalService(_service!);
          }
        });
      }
    } else {
      _loadService();
    }
  }

  Future<void> _loadService() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final service = await CatalogApi.getService(
        widget.serviceId,
        addressId: widget.addressId,
        audience: widget.initialAnswers['beauty_audience']?.toString(),
        categoryAnswers: widget.initialAnswers,
      );
      if (mounted) setState(() => _service = service);
      if (mounted) unawaited(_loadFavoriteState(service.id));
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
    if (mounted && widget.openElectricalAddOnLoad && _service != null &&
        !_electricalPopupStarted) {
      _electricalPopupStarted = true;
      await _addElectricalService(_service!);
    }
  }


  Future<void> _loadFavoriteState(int serviceId) async {
    final version = ++_favoriteVersion;
    try {
      final favoriteId = await FavoriteApi.favoriteIdForService(serviceId);
      if (mounted && version == _favoriteVersion) setState(() => _favoriteId = favoriteId);
    } catch (_) {
      // Catalogue browsing must remain available if favorites are temporarily offline.
    }
  }

  Future<void> _toggleFavorite() async {
    final service = _service;
    if (service == null || _favoriteSaving) return;
    _favoriteVersion++;
    setState(() => _favoriteSaving = true);
    try {
      if (_favoriteId != null) {
        await FavoriteApi.removeFavorite(_favoriteId!);
        if (mounted) {
          setState(() => _favoriteId = null);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(AirwayText.tr('Removed from favorites.', 'पसंदीदा से हटा दिया गया।'))),
          );
        }
      } else {
        final favorite = await FavoriteApi.addFavorite(service.id);
        if (mounted) {
          setState(() => _favoriteId = int.tryParse('${favorite['id']}'));
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(AirwayText.tr('Added to favorites.', 'पसंदीदा में जोड़ दिया गया।'))),
          );
        }
      }
    } catch (_) {
      if (mounted) {
        unawaited(_loadFavoriteState(service.id));
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AirwayText.tr('Could not update favorites. Try again.', 'पसंदीदा अपडेट नहीं हो सके। फिर कोशिश करें।'))),
        );
      }
    } finally {
      if (mounted) setState(() => _favoriteSaving = false);
    }
  }

  Future<void> _addElectricalService(Service service) async {
    await startSelection(service);
    if (mounted && widget.openElectricalAddOnLoad) Navigator.of(context).maybePop();
  }

  Widget _bookingBar(Service service) {
    final t = AirwayText.tr;
    final variants = matchingVariants(service);
    final quote = service.pricingType == 'quote' || service.bookingMode == 'inspection';
    final prices = variants.map((v) => v.price).where((value) => value > 0);
    final lowest = prices.isEmpty ? 0.0 : prices.reduce((a, b) => a < b ? a : b);
    String price(double n) => n.toStringAsFixed(n % 1 == 0 ? 0 : 2);
    final text = quote ? (service.visitFee > 0
        ? t('Visit fee ₹${price(service.visitFee)}', 'विज़िट शुल्क ₹${price(service.visitFee)}')
        : t('Quote after inspection', 'जाँच के बाद अनुमान'))
        : lowest <= 0 ? t('Service options', 'सेवा के विकल्प')
        : t('From ₹${price(lowest)}', '₹${price(lowest)} से');
    final enabled = service.isAvailable && (variants.isNotEmpty || service.variants.isEmpty);
    return SafeArea(top: false, child: Container(
      decoration: const BoxDecoration(color: Colors.white, boxShadow: [
        BoxShadow(color: Color(0x181C4C35), blurRadius: 18, offset: Offset(0, -2)),
      ]),
      padding: const EdgeInsets.fromLTRB(18, 12, 18, 12),
      child: Wrap(spacing: 12, runSpacing: 6, alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center, children: [
          Text(text, style: CustomerUi.heading),
          FilledButton.icon(
            style: CustomerUi.primary,
            onPressed: enabled && addingService == null ? () => startSelection(service) : null,
            icon: addingService != null ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.add_shopping_cart_outlined, size: 18),
            label: Text(!enabled ? t('Unavailable', 'उपलब्ध नहीं')
                : variants.length > 1 ? t('Choose package', 'पैकेज चुनें')
                : t('Choose details', 'जानकारी चुनें')),
          ),
        ]),
    ));
  }

  @override
  Widget build(BuildContext context) {
    // This route only hosts the modal. Keep the service list visible beneath it.
    if (widget.openElectricalAddOnLoad) return const SizedBox.shrink();
    return Scaffold(
      backgroundColor: _Ui.bg,
      appBar: AppBar(
        title: Text(_service?.categoryName ?? AirwayText.tr('Service', 'सेवा'),
            style: CustomerUi.heading, maxLines: 1, overflow: TextOverflow.ellipsis),
        backgroundColor: _Ui.bg,
        actions: [
          IconButton(
            tooltip: _favoriteId == null ? AirwayText.tr('Add to favorites', 'पसंदीदा में जोड़ें')
                : AirwayText.tr('Remove from favorites', 'पसंदीदा से हटाएँ'),
            onPressed: _favoriteSaving || _service == null ? null : _toggleFavorite,
            icon: _favoriteSaving
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : Icon(
                    _favoriteId == null ? Icons.favorite_border_rounded : Icons.favorite_rounded,
                    color: _favoriteId == null ? null : Colors.redAccent,
                  ),
          ),
          CustomerCartBadge(
            color: _Ui.violet,
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const CustomerCartScreen()),
            ),
          ),
        ],
      ),
      bottomNavigationBar: _loading || _error != null || _service == null ? null : Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CustomerMiniCart(onTap: () => Navigator.push<void>(
            context, MaterialPageRoute(builder: (_) => const CustomerCartScreen())),
          ),
          _bookingBar(_service!),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: _Ui.violet))
          : _error != null || _service == null
          ? _errorWidget()
          : _buildBody(),
    );
  }

  Widget _buildBody() {
    final service = _service!;
    final variants = matchingVariants(service);
    final addressId = widget.addressId;
    // Count a rendered detail, never a tap, a failed load or a modal host.
    if (!_visitReported && addressId != null && service.isAvailable &&
        ModalRoute.isCurrentOf(context) == true) {
      _visitReported = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
        ServiceDetailScreen._visits.add((
          addressId: addressId,
          service: service,
          answers: Map<String, dynamic>.unmodifiable(widget.initialAnswers),
        ));
      });
    }
    return CustomerUi.frame(CustomScrollView(
      slivers: [
        _imageSliver(service),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  service.displayTitle,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w900,
                    color: _Ui.ink,
                  ),
                ),
                const SizedBox(height: 9),
                Wrap(spacing: 10, runSpacing: 6, children: [
                  if (service.durationMinutes > 0)
                    Text(AirwayText.tr('${service.durationMinutes} min', '${service.durationMinutes} मिनट'), style: CustomerUi.action),
                  if (variants.isNotEmpty)
                    Text(AirwayText.tr('${variants.length} packages', '${variants.length} पैकेज'), style: CustomerUi.action),
                ]),
                if (service.description?.isNotEmpty ?? false) ...[
                  const SizedBox(height: 12),
                  Text(
                    service.description!,
                    style: const TextStyle(
                      fontSize: 14,
                      height: 1.6,
                      color: _Ui.ink,
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                for (final entry in [
                  (AirwayText.tr('Included', 'शामिल'), service.qualityPolicy['inclusions']),
                  (AirwayText.tr('Not included', 'शामिल नहीं'), service.qualityPolicy['exclusions']),
                  (AirwayText.tr('Warranty terms', 'वारंटी की शर्तें'), service.qualityPolicy['warranty_terms']),
                ])
                  if (entry.$2?.toString().trim().isNotEmpty == true) ...[
                    Text(entry.$1, style: CustomerUi.title),
                    Text(entry.$2.toString(), style: CustomerUi.detail),
                    const SizedBox(height: 8),
                  ],
                if (service.visitFee > 0)
                  _infoRow(
                    Icons.local_atm_rounded,
                    AirwayText.tr('Visit fee · ${_price(service.visitFee)}', 'विज़िट शुल्क · ${_price(service.visitFee)}'),
                  ),
                if (service.audience != 'all')
                  _infoRow(Icons.person_rounded, service.audienceDisplay),
                if (service.bookingMode == 'inspection' || service.pricingType == 'quote')
                  Padding(
                    padding: const EdgeInsets.only(top: 14),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(13),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFFF7E8),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        AirwayText.tr('The visit fee covers inspection. Review the repair estimate before approving work.',
                            'विज़िट शुल्क जाँच के लिए है। काम की मंज़ूरी देने से पहले अनुमान देखें।'),
                        style: const TextStyle(fontSize: 12, height: 1.45, color: Color(0xFF77551E)),
                      ),
                    ),
                  ),
                if (service.requiresFemaleWorker)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      AirwayText.tr('Female worker available on request', 'अनुरोध पर महिला प्रोफ़ेशनल उपलब्ध हैं'),
                      style: TextStyle(fontSize: 12, color: _Ui.sub),
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (variants.isNotEmpty) ...[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: Text(
                AirwayText.tr('Packages', 'पैकेज'),
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: _Ui.ink,
                ),
              ),
            ),
          ),
          SliverList.builder(
            itemCount: variants.length,
            itemBuilder: (context, index) {
              final v = variants[index];
              return Padding(padding: const EdgeInsets.fromLTRB(14, 0, 14, 9),
                child: _variantCard(v, service.categoryName, service.audience,
                  service.pricingType == 'per_unit' ? service.unitLabel : '',
                  showAdd: service.isAvailable,
                  onAdd: addingService == null ? () => startSelection(service, initial: v) : null,
                ));
            },
          ),
        ],
        if (service.addons.isNotEmpty) ...[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: Text(
                AirwayText.tr('Add-ons', 'अतिरिक्त सेवाएँ'),
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: _Ui.ink,
                ),
              ),
            ),
          ),
          SliverList.builder(
            itemCount: service.addons.length,
            itemBuilder: (_, index) => Padding(padding: const EdgeInsets.fromLTRB(14, 0, 14, 9),
                child: _addonCard(service.addons[index], service.categoryName)),
          ),
        ],
        const SliverToBoxAdapter(child: SizedBox(height: 28)),
      ],
    ));
  }

  Widget _photoPreview(Service service, int index, String url, Widget child) {
    final tag = ('service-photo', service.id, index);
    final reduced = AirMotion.reduced(context);
    Widget image(Widget content) => reduced ? content : Hero(tag: tag, child: content);
    return Semantics(button: true, label: AirwayText.tr('Enlarge photo', 'फ़ोटो बड़ी करें'),
      child: GestureDetector(
        onTap: () => Navigator.of(context).push<void>(PageRouteBuilder(
          transitionDuration: AirMotion.time(context, 270),
          reverseTransitionDuration: AirMotion.time(context),
          pageBuilder: (_, __, ___) => Scaffold(backgroundColor: Colors.black,
            appBar: AppBar(backgroundColor: Colors.black, foregroundColor: Colors.white),
            body: Center(child: InteractiveViewer(maxScale: 4, child: image(CatalogImageResolver.photo(url,
              fallback: CatalogImageResolver.forService(
                title: service.title, categoryName: service.categoryName, audience: service.audience),
              cacheWidth: 1080, width: double.infinity, fit: BoxFit.contain,
              errorBuilder: (_, __, ___) => const Icon(Icons.image_not_supported_outlined, color: Colors.white)))))),
        )),
        child: Stack(fit: StackFit.expand, children: [
          image(child),
          const Positioned(left: 12, bottom: 12, child: CircleAvatar(radius: 16,
            backgroundColor: Colors.black45, child: Icon(Icons.zoom_out_map, size: 17, color: Colors.white))),
        ]),
      ));
  }

  Widget _imageSliver(Service service) {
    final imageUrls = <String>[
      if (service.image?.isNotEmpty == true) service.image!,
      ...service.images
          .map((item) => item.image)
          .where((image) => image.isNotEmpty),
    ];
    if (imageUrls.isEmpty) {
      final fallback = CatalogImageResolver.forService(
        title: service.title,
        categoryName: service.categoryName,
        audience: service.audience,
      );
      if (fallback != null) imageUrls.add(fallback);
    }
    if (imageUrls.isEmpty) {
      return SliverToBoxAdapter(
        child: Container(
          height: 190,
          color: const Color(0xFFEAF1EA),
          alignment: Alignment.center,
          child: const Icon(
            Icons.home_repair_service_rounded,
            color: Color(0xFF315C46),
            size: 52,
          ),
        ),
      );
    }
    return SliverToBoxAdapter(
      child: SizedBox(
        height: 220,
        child: Stack(fit: StackFit.expand, children: [
          PageView.builder(
          onPageChanged: (index) => setState(() => _photo = index),
          itemCount: imageUrls.length,
          itemBuilder: (context, index) => _photoPreview(service, index, imageUrls[index], CatalogImageResolver.photo(
            imageUrls[index], fallback: CatalogImageResolver.forService(
              title: service.title, categoryName: service.categoryName, audience: service.audience),
            cacheWidth: 1080,
            width: double.infinity,
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => Container(
              color: const Color(0xFFEAF1EA),
              alignment: Alignment.center,
              child: const Icon(
                Icons.broken_image_outlined,
                color: Color(0xFF987451),
                size: 42,
              ),
            ),
          )),
        ),
          if (imageUrls.length > 1)
            Positioned(right: 16, bottom: 12, child: DecoratedBox(
              decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(14)),
              child: Padding(padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 10),
                child: Text('${_photo + 1} / ${imageUrls.length}', style: CustomerUi.action.copyWith(color: Colors.white))),
            )),
        ]),
      ),
    );
  }

  Widget _infoRow(IconData icon, String label) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Row(
      children: [
        Icon(icon, size: 18, color: _Ui.violet),
        const SizedBox(width: 8),
        Expanded(child: Text(label, style: const TextStyle(fontSize: 14, color: _Ui.ink))),
      ],
    ),
  );

  Widget _variantCard(
    ServiceVariant v,
    String categoryName,
    String audience,
    String unitLabel, {
    bool showAdd = false,
    VoidCallback? onAdd,
  }) {
    final variantImage = v.image?.isNotEmpty == true
        ? v.image!
        : CatalogImageResolver.forService(
              title: v.title,
              categoryName: categoryName,
              audience: audience,
            ) ??
            CatalogImageResolver.forService(
              title: categoryName,
              categoryName: categoryName,
              audience: audience,
            );
    final t = AirwayText.tr;
    return CustomerPanel(
      onTap: showAdd ? onAdd : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _thumbnail(variantImage, 66),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(v.displayTitle, style: CustomerUi.heading),
            if (v.durationMinutes != null && v.durationMinutes! > 0)
              Text(t('${v.durationMinutes} min', '${v.durationMinutes} मिनट'), style: CustomerUi.detail),
            if (v.description?.trim().isNotEmpty == true) ...[
              const SizedBox(height: 4),
              Text(v.description!.trim(), style: CustomerUi.detail),
            ],
          ])),
        ]),
        if (v.includedTasks.isNotEmpty) ...[
          const SizedBox(height: 8),
          for (final task in v.includedTasks)
            Padding(padding: const EdgeInsets.only(top: 4), child: Row(
              crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Icon(Icons.check_circle_outline, size: 16, color: CustomerUi.accent),
                const SizedBox(width: 7),
                Expanded(child: Text(task, style: CustomerUi.detail)),
              ])),
        ],
        const Divider(height: 20, color: CustomerUi.line),
        Wrap(spacing: 10, runSpacing: 6, alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center, children: [
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(v.price > 0 ? '${_price(v.price)}${unitLabel.isEmpty ? '' : ' / $unitLabel'}'
                : t('Price on request', 'अनुरोध पर कीमत'), style: CustomerUi.heading),
            if (v.mrp > v.price && v.price > 0) Wrap(spacing: 6, children: [
              Text(_price(v.mrp), style: CustomerUi.detail.copyWith(decoration: TextDecoration.lineThrough)),
              if (v.discountPercent > 0) Text(t('${v.discountPercent}% off', '${v.discountPercent}% छूट'),
                  style: CustomerUi.action),
            ]),
          ]),
          if (showAdd) FilledButton(onPressed: onAdd, style: CustomerUi.primary,
              child: Text(t('Choose', 'चुनें'))),
        ]),
      ]),
    );
  }

  String _price(double price) => '₹${price.toStringAsFixed(price % 1 == 0 ? 0 : 2)}';

  Widget _thumbnail(String? image, double size) => ClipRRect(
    borderRadius: BorderRadius.circular(12),
    child: image == null || image.isEmpty ? _optionImagePlaceholder(size: size) :
      CatalogImageResolver.photo(image, width: size, height: size, fit: BoxFit.cover,
          cacheWidth: (MediaQuery.devicePixelRatioOf(context) * size).ceil(),
          errorBuilder: (_, _, _) => _optionImagePlaceholder(size: size)),
  );

  Widget _addonCard(AddOn a, String categoryName) {
    final addonImage = a.image?.isNotEmpty == true
        ? a.image!
        : CatalogImageResolver.forService(
              title: a.title,
              categoryName: categoryName,
            ) ??
            CatalogImageResolver.forService(
              title: categoryName,
              categoryName: categoryName,
            );
    return CustomerPanel(child: Row(children: [
      _thumbnail(addonImage, 54),
      const SizedBox(width: 11),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(a.displayTitle, style: CustomerUi.title),
        if (a.description?.trim().isNotEmpty == true) Text(a.description!.trim(), style: CustomerUi.detail),
        const SizedBox(height: 4),
        Text(a.price > 0 ? _price(a.price) : AirwayText.tr('Price on request', 'अनुरोध पर कीमत'),
            style: CustomerUi.action),
      ])),
    ]));
  }

  Widget _optionImagePlaceholder({double size = 76}) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: const Color(0xFFEAF1EA),
      borderRadius: BorderRadius.circular(10),
    ),
    alignment: Alignment.center,
    child: const Icon(Icons.photo_outlined, color: Color(0xFF748078), size: 25),
  );

  Widget _errorWidget() => Center(child: SingleChildScrollView(
    padding: const EdgeInsets.all(22),
    child: CustomerMessage(
      icon: Icons.cloud_off_rounded, title: AirwayText.tr('Could not load service', 'सेवा नहीं मिल पाई'),
      detail: AirwayText.tr('Please check your connection and try again.', 'कनेक्शन जाँचकर फिर कोशिश करें।'),
      action: AirwayText.tr('Retry', 'फिर कोशिश करें'), onPressed: _loadService,
    )));
}
