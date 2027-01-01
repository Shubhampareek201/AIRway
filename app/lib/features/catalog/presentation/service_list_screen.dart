import 'package:airway/features/catalog/data/service_search.dart';
import 'service_selection.dart';
import 'package:airway/core/widgets/customer_ui.dart';

import 'package:flutter/material.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/features/catalog/data/catalog_api.dart';
import 'package:airway/features/catalog/data/catalog_models.dart';
import 'package:airway/features/catalog/data/catalog_image_resolver.dart';
import 'package:airway/features/catalog/data/beauty_audience.dart';
import 'package:airway/features/catalog/presentation/service_detail_screen.dart';
import 'package:airway/features/booking/presentation/customer_cart_screen.dart';
import 'package:airway/features/booking/presentation/customer_cart_badge.dart';
import 'package:airway/core/localization/airway_text.dart';

/// Backend-driven service listing. Service photography uses the same canonical
/// resolver as Home and service details; admin-uploaded images take priority.
class ServiceListScreen extends StatefulWidget {
  final int categoryId;
  final String? categoryTitle;
  final int? addressId;
  final Map<String, dynamic> initialAnswers;
  final bool includeDescendants;

  const ServiceListScreen({
    super.key,
    required this.categoryId,
    this.categoryTitle,
    this.addressId,
    this.initialAnswers = const {},
    this.includeDescendants = false,
  });

  @override
  State<ServiceListScreen> createState() => _ServiceListScreenState();
}

class _ServiceListScreenState extends State<ServiceListScreen> with ServiceSelection<ServiceListScreen> {
  @override
  Map<String, dynamic> get selectionAnswers => widget.initialAnswers;
  List<ServiceSearchEntry> _services = [];
  bool _loading = true;
  String? _error;
  final _searchController = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    _loadServices();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadServices() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait([
        CatalogApi.listServices(
          category: widget.includeDescendants ? null : widget.categoryId,
          addressId: widget.addressId,
          audience: widget.initialAnswers['beauty_audience']?.toString(),
          categoryAnswers: widget.initialAnswers,
        ),
        if (widget.includeDescendants) CatalogApi.listCategories(
          addressId: widget.addressId,
          audience: widget.initialAnswers['beauty_audience']?.toString(),
        ),
      ]);
      var services = results[0] as List<Service>;
      if (widget.includeDescendants) {
        final categories = results[1] as List<Category>;
        final descendantIds = <int>{};
        void collect(List<Category> items) {
          for (final item in items) {
            descendantIds.add(item.id);
            collect(item.children);
          }
        }
        void findAndCollect(List<Category> items) {
          for (final item in items) {
            if (item.id == widget.categoryId) {
              descendantIds.add(item.id);
              collect(item.children);
              return;
            }
            findAndCollect(item.children);
          }
        }
        findAndCollect(categories);
        services = services
            .where((service) => descendantIds.contains(service.categoryId))
            .toList();
      }
      if (!mounted) return;
      setState(() {
        final audience = widget.initialAnswers['beauty_audience']?.toString();
        _services = [
          for (final service in services)
            if (audience == null || BeautyAudience.includes(selected: audience, serviceAudience: service.audience))
              ServiceSearchEntry(service, includeDescription: true),
        ];
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  List<Service> get _filteredServices => searchServices(_services, _query);

  double _displayPrice(Service service) {
    final prices = matchingVariants(service).map((v) => v.price).where((value) => value > 0);
    return prices.isEmpty ? 0 : prices.reduce((a, b) => a < b ? a : b);
  }

  void _openService(Service service) {
    Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => ServiceDetailScreen(
          serviceId: service.id,
          addressId: widget.addressId,
          initialAnswers: widget.initialAnswers,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final title = _audienceTitle;
    final services = _filteredServices;
    return Scaffold(
      backgroundColor: AirwayColors.background,
      appBar: AppBar(
        title: Text(title, style: CustomerUi.page),
        backgroundColor: AirwayColors.background,
        actions: [
          CustomerCartBadge(
            onTap: () => Navigator.push<void>(
              context,
              MaterialPageRoute(builder: (_) => const CustomerCartScreen()),
            ),
          ),
        ],
      ),
      bottomNavigationBar: CustomerMiniCart(safeBottom: true, onTap: () => Navigator.push<void>(
        context, MaterialPageRoute(builder: (_) => const CustomerCartScreen())),
      ),
      body: Column(
        children: [
          _searchBar(),
          Expanded(
            child: _loading
                ? const Center(
                    child: CircularProgressIndicator(color: AirwayColors.primary),
                  )
                : _error != null
                    ? _errorWidget()
                    : services.isEmpty
                        ? _emptyState()
                        : _buildList(services),
          ),
        ],
      ),
    );
  }

  Widget _searchBar() => Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
        child: TextField(
          controller: _searchController,
          textInputAction: TextInputAction.search,
          onChanged: (value) => setState(() => _query = value),
          decoration: InputDecoration(
            hintText: AirwayText.tr('Search ${widget.categoryTitle ?? "services"}...', '${widget.categoryTitle ?? "सेवाएँ"} खोजें...'),
            hintStyle: const TextStyle(
              fontSize: 13.5,
              color: AirwayColors.textSecondary,
            ),
            prefixIcon: const Icon(Icons.search_rounded, color: AirwayColors.primary),
            suffixIcon: _query.isNotEmpty
                ? IconButton(
                    tooltip: AirwayText.tr('Clear search', 'खोज हटाएँ'),
                    onPressed: () {
                      _searchController.clear();
                      setState(() => _query = '');
                    },
                    icon: const Icon(Icons.close_rounded, size: 19),
                  )
                : null,
            filled: true,
            fillColor: AirwayColors.surface,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(17),
              borderSide: BorderSide.none,
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(17),
              borderSide: BorderSide.none,
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(17),
              borderSide: const BorderSide(color: AirwayColors.primary, width: 1.5),
            ),
            contentPadding: const EdgeInsets.symmetric(vertical: 15),
          ),
        ),
      );

  Widget _buildList(List<Service> services) {
    final t = AirwayText.tr;
    return CustomerUi.frame(ListView.separated(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 28),
      itemCount: services.length + 1,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (_, index) {
        if (index == 0) return Text(t('${services.length} services', '${services.length} सेवाएँ'),
            style: CustomerUi.heading);
        return _serviceCard(services[index - 1]);
      },
    ));
  }

  String get _audienceTitle {
    final category = widget.categoryTitle ?? 'Services';
    switch (widget.initialAnswers['beauty_audience']?.toString()) {
      case BeautyAudience.men:
        return "Men's $category";
      case BeautyAudience.women:
        return "Women's $category";
      case BeautyAudience.both:
        return "Unisex $category";
      default:
        return category;
    }
  }

  Widget _serviceImage(Service service) {
    final imageUrl = (service.image?.isNotEmpty == true)
        ? service.image!
        : service.images.isNotEmpty
            ? service.images.first.image
            : CatalogImageResolver.forService(
                title: service.title,
                categoryName: service.categoryName,
                audience: service.audience,
              );
    return ClipRRect(
      borderRadius: BorderRadius.circular(11),
      child: SizedBox(
        width: 76,
        height: 76,
        child: imageUrl == null || imageUrl.isEmpty
            ? Container(
                color: AirwayColors.primarySoft,
                alignment: Alignment.center,
                child: const Icon(
                  Icons.home_repair_service_rounded,
                  color: AirwayColors.primary,
                  size: 30,
                ),
              )
            : CatalogImageResolver.photo(
                imageUrl, cacheWidth: 300,
                fallback: CatalogImageResolver.forService(title: service.title,
                    categoryName: service.categoryName, audience: service.audience),
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => Container(
                  color: AirwayColors.primarySoft,
                  alignment: Alignment.center,
                  child: const Icon(
                    Icons.broken_image_outlined,
                    color: AirwayColors.primary,
                    size: 28,
                  ),
                ),
              ),
      ),
    );
  }

  Widget _serviceCard(Service service) {
    final price = _displayPrice(service);
    final t = AirwayText.tr;
    final packages = matchingVariants(service).length;
    String amount(double n) => n.toStringAsFixed(n % 1 == 0 ? 0 : 2);
    final unit = service.pricingType == 'per_unit' && service.unitLabel.isNotEmpty
        ? ' / ${service.unitLabel}' : '';
    final cost = service.pricingType == 'quote' || service.bookingMode == 'inspection'
        ? service.visitFee > 0 ? t('Visit ₹${amount(service.visitFee)}', 'विज़िट ₹${amount(service.visitFee)}')
            : t('Inspection & quote', 'निरीक्षण और अनुमान')
        : price > 0 ? t('From ₹${amount(price)}$unit', '₹${amount(price)}$unit से') : t('View price', 'कीमत देखें');
    return CustomerPanel(key: ValueKey(service.id), padding: const EdgeInsets.all(12),
      onTap: service.isAvailable ? () => _openService(service) : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          _serviceImage(service),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(service.displayTitle, style: CustomerUi.heading),
            Wrap(spacing: 8, runSpacing: 4, children: [
              if (service.durationMinutes > 0)
                Text(t('${service.durationMinutes} min', '${service.durationMinutes} मिनट'), style: CustomerUi.detail),
              if (packages > 1)
                Text(t('$packages packages', '$packages पैकेज'), style: CustomerUi.action),
              if (service.bookingMode == 'inspection' || service.pricingType == 'quote')
                Text(t('Inspection', 'जाँच'), style: CustomerUi.action),
            ]),
            if (service.description?.trim().isNotEmpty == true)
              Text(service.description!.trim(), style: CustomerUi.detail, maxLines: 2, overflow: TextOverflow.ellipsis),
          ])),
          const Icon(Icons.chevron_right_rounded, size: 18, color: CustomerUi.sub),
        ]),
        const Divider(height: 20, color: CustomerUi.line),
        Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
          Text(cost, style: CustomerUi.title.copyWith(color: CustomerUi.accent)),
          FilledButton(
            style: CustomerUi.primary.copyWith(minimumSize: const WidgetStatePropertyAll(Size(88, 48))),
            onPressed: service.isAvailable && addingService == null ? () => startSelection(service) : null,
            child: addingService == service.id ? const SizedBox.square(dimension: 16,
              child: CircularProgressIndicator(strokeWidth: 2)) : Text(!service.isAvailable
                ? t('Unavailable', 'उपलब्ध नहीं') : packages > 1 ? t('Choose package', 'पैकेज चुनें') : t('Choose', 'चुनें')),
          ),
        ]),
      ]),
    );
  }

  Widget _emptyState() {
    final t = AirwayText.tr;
    final filtered = _query.trim().isNotEmpty;
    return Center(child: SingleChildScrollView(padding: const EdgeInsets.all(20),
      child: CustomerMessage(
        icon: filtered ? Icons.search_off_rounded : Icons.grid_view_rounded,
        title: filtered ? t('No matches', 'कोई सेवा नहीं मिली') : t('No services available', 'सेवा उपलब्ध नहीं है'),
        detail: filtered ? t('Try a service or package name.', 'सेवा या पैकेज का नाम लिखें।')
            : t('Check another category or try again later.', 'दूसरी श्रेणी देखें या बाद में कोशिश करें।'),
        action: filtered ? t('Clear search', 'खोज हटाएँ') : t('Retry', 'फिर कोशिश करें'),
        onPressed: filtered ? () {
          _searchController.clear();
          setState(() => _query = '');
        } : _loadServices,
      ),
    ));
  }

  Widget _errorWidget() => Center(child: SingleChildScrollView(
    padding: const EdgeInsets.all(20),
    child: CustomerMessage(
      icon: Icons.cloud_off_rounded, title: AirwayText.tr('Services unavailable', 'सेवाएँ नहीं मिल पाईं'),
      detail: AirwayText.tr('Check your connection and try again.', 'कनेक्शन जाँचकर फिर कोशिश करें।'),
      action: AirwayText.tr('Retry', 'फिर कोशिश करें'), onPressed: _loadServices,
    )));
}
