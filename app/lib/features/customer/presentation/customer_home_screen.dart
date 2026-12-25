import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/core/storage/secure_session_storage.dart';
import 'package:airway/features/location/data/location_api.dart';
import 'package:airway/features/location/presentation/address_picker_screen.dart';
import 'package:airway/features/location/presentation/location_widgets.dart';
import 'package:airway/features/welcome/presentation/welcome_screen.dart';
import 'package:airway/features/booking/presentation/booking_list_screen.dart';
import 'package:airway/features/booking/data/booking_api.dart';
import 'package:airway/features/booking/presentation/customer_order_screen.dart';
import 'package:airway/features/notification/data/push_notification_service.dart';
import 'package:airway/features/booking/presentation/customer_cart_screen.dart';
import 'package:airway/features/booking/presentation/customer_cart_badge.dart';
import 'package:airway/features/favorites/data/favorite_api.dart';
import 'package:airway/features/notification/presentation/notification_bell_button.dart';
import 'package:airway/features/ratings/presentation/ratings_screen.dart';
import 'package:airway/features/account/presentation/account_profile_screen.dart';
import 'package:airway/features/account/presentation/notification_preferences_screen.dart';
import 'package:airway/features/account/presentation/account_preferences_screen.dart';
import 'package:airway/core/localization/airway_locale.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/features/account/presentation/account_referrals_screen.dart';
import 'package:airway/features/account/presentation/account_deletion_screen.dart';
import 'package:airway/features/account/presentation/legal_documents_screen.dart';
import 'package:airway/features/account/presentation/account_security_screen.dart';
import 'package:airway/features/account/presentation/payment_options_screen.dart';
import 'package:airway/features/account/presentation/help_support_screen.dart';
import 'package:airway/features/favorites/presentation/favorite_services_screen.dart';
import 'package:airway/features/wallet/presentation/wallet_screen.dart';
import 'package:airway/features/worker/presentation/worker_application_screen.dart';
import 'package:airway/features/worker/presentation/worker_dashboard_screen.dart';
import 'package:airway/features/worker/data/worker_app_api.dart';
import 'package:airway/features/catalog/data/catalog_api.dart';
import 'package:airway/features/catalog/data/catalog_models.dart';
import 'package:airway/features/catalog/data/catalog_image_resolver.dart';
import 'package:airway/features/catalog/presentation/service_categories_screen.dart';
import 'package:airway/features/catalog/presentation/car_wash_vehicle_screen.dart';
import 'package:airway/features/catalog/presentation/category_decision_screen.dart';
import 'package:airway/features/catalog/presentation/beauty_audience_screen.dart';
import 'package:airway/features/catalog/data/catalog_category_image_resolver.dart';
import 'package:airway/features/catalog/data/beauty_audience.dart';
import 'package:airway/features/catalog/presentation/service_list_screen.dart';
import 'package:airway/features/catalog/presentation/service_detail_screen.dart'
    as catalog;

part 'home_discovery.dart';
part 'home_appointment.dart';

// AIRway customer home. Address, catalogue, pricing and nearby partners are loaded from authenticated APIs.
class _Ui {
  static const green = AirwayColors.primary;
  static const ink = AirwayColors.text;
  static const sub = AirwayColors.textSecondary;
  static const bg = AirwayColors.background;
  static const pale = Color(0xFFEAF1EA);
  static const line = Color(0xFFEAE6DE);
}

class CustomerHomeScreen extends StatefulWidget {
  const CustomerHomeScreen({super.key});
  @override
  State<CustomerHomeScreen> createState() => _CustomerHomeScreenState();
}

class _CustomerHomeScreenState extends State<CustomerHomeScreen> {
  StreamSubscription<RemoteMessage>? _pushOpenSubscription;
  Timer? _serviceOtpRefreshTimer;
  List<Map<String, dynamic>> _appointmentsOnHome = [];
  List<Map<String, dynamic>> _addresses = [];
  List<Category> _catalogCategories = [];
  List<Service> _popularCatalogServices = [];
  List<CatalogBanner> _homeBanners = [];
  String? _catalogError;
  bool _loading = true;
  String? _error;
  int _tab = 0;
  String _query = '';
  String _customerName = 'there';
  Map<String, dynamic>? _accountData;
  List<Map<String, dynamic>> _nearbyWorkers = [];
  bool _workersLoading = false;
  String? _workersError;
  String? _workersMessage;
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _homeScroll = ScrollController();
  final _recentTerms = <String>[];
  bool _searching = false;
  int _refreshVersion = 0;
  bool _readingOrders = false;
  bool _repeatOrderRefresh = false;
  List<_PastService> _pastServices = const [];
  final _favoriteIds = <int, int>{};
  final _saving = <int>{};
  int _favoritesVersion = 0;
  bool _favoritesReady = false;
  int? _openingService;

  int? get _addressId => int.tryParse('${_active?['id']}');

  Map<String, dynamic>? _workerProfile;
  String? _workerStatus;
  String? _workerRejectionReason;

  @override
  void initState() {
    super.initState();
    PushNotificationService.initializeForAuthenticatedUser().catchError((_) {});
    _pushOpenSubscription = FirebaseMessaging.onMessageOpenedApp.listen(_handlePushOpen);
    FirebaseMessaging.instance.getInitialMessage().then((message) {
      if (message != null) _handlePushOpen(message);
    });
    _refresh();
    _serviceOtpRefreshTimer = Timer.periodic(
      const Duration(seconds: 20),
      (_) {
        if (mounted && _tab == 0 && !_searching && _addressId != null &&
            WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
            ModalRoute.of(context)?.isCurrent == true) {
          unawaited(_loadHomeOrders());
        }
      },
    );
  }

  void _handlePushOpen(RemoteMessage message) {
    if (!mounted || message.data['notification_kind'] != 'customer_completion_otp') return;
    final orderId = int.tryParse(message.data['order_id']?.toString() ?? '');
    if (orderId == null) return;
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => CustomerOrderScreen(orderId: orderId),
    ));
  }

  @override
  void dispose() {
    _pushOpenSubscription?.cancel();
    _serviceOtpRefreshTimer?.cancel();
    _search.dispose();
    _searchFocus.dispose();
    _homeScroll.dispose();
    super.dispose();
  }

  Map<String, dynamic>? get _active {
    for (final a in _addresses) {
      if (a['is_default'] == true) return a;
    }
    return _addresses.isEmpty ? null : _addresses.first;
  }

  Future<void> _refresh() async {
    if (!mounted) return;
    final version = ++_refreshVersion;
    setState(() {
      _loading = true;
      _error = null;
      _workersError = null;
      _workersMessage = null;
      _nearbyWorkers = [];
      _catalogError = null;
      _catalogCategories = [];
      _popularCatalogServices = [];
      _homeBanners = [];
    });
    unawaited(_loadCustomerName());
    try {
      final list = await LocationApi.addresses();
      if (!mounted || version != _refreshVersion) return;
      setState(() => _addresses = list);
      final id = _addressId;
      if (id == null) return;
      unawaited(_loadNearbyWorkers('$id'));
      unawaited(_loadHomeOrders());
      unawaited(_loadFavorites());
      await _loadCatalog(id, version);
    } catch (_) {
      if (mounted && version == _refreshVersion) {
        setState(() => _error = AirwayText.tr(
          'Could not load your address. Check your connection and try again.',
          'पता लोड नहीं हुआ। कनेक्शन जाँचकर फिर कोशिश करें।',
        ));
      }
    } finally {
      if (mounted && version == _refreshVersion) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _loadCatalog(int addressId, int version) async {
    // Banners and recommendations are optional. Neither can block browsing.
    Future<List<T>> read<T>(Future<List<T>> source, {bool essential = false}) async {
      try {
        return await source;
      } catch (_) {
        if (essential && mounted && version == _refreshVersion) {
          setState(() => _catalogError = AirwayText.tr(
            'Could not load categories.', 'श्रेणियाँ लोड नहीं हो सकीं।',
          ));
        }
        return <T>[];
      }
    }

    unawaited(read(CatalogApi.listBanners(addressId: addressId)).then((items) {
      if (mounted && version == _refreshVersion) {
        setState(() => _homeBanners = items);
      }
    }));
    unawaited(read(CatalogApi.listServices(popular: true, addressId: addressId)).then((items) {
      if (mounted && version == _refreshVersion) {
        setState(() => _popularCatalogServices =
            items.where((s) => s.isAvailable).toList());
      }
    }));
    final categories = await read(CatalogApi.listCategories(addressId: addressId), essential: true);
    if (mounted && version == _refreshVersion) {
      setState(() => _catalogCategories = categories);
    }
  }

  Future<void> _loadFavorites() async {
    if (!mounted || _saving.isNotEmpty) return;
    final version = ++_favoritesVersion;
    try {
      final favorites = await FavoriteApi.listFavorites();
      if (!mounted || version != _favoritesVersion) return;
      final ids = <int, int>{};
      for (final favorite in favorites) {
        final id = int.tryParse('${favorite['id']}');
        final service = int.tryParse('${favorite['service_id']}');
        if (id != null && service != null) ids[service] = id;
      }
      setState(() {
        _favoriteIds
          ..clear()
          ..addAll(ids);
        _favoritesReady = true;
      });
    } catch (_) {
      // A tap can still look up the specific service when the list is offline.
      if (mounted && version == _favoritesVersion) setState(() => _favoritesReady = false);
    }
  }

  Future<void> _toggleFavorite(int serviceId) async {
    if (_saving.contains(serviceId)) return;
    _favoritesVersion++;
    setState(() => _saving.add(serviceId));
    try {
      final id = _favoritesReady
          ? _favoriteIds[serviceId]
          : await FavoriteApi.favoriteIdForService(serviceId);
      if (id == null) {
        final response = await FavoriteApi.addFavorite(serviceId);
        final savedId = int.tryParse('${response['id']}');
        if (savedId == null) throw const FormatException();
        _favoriteIds[serviceId] = savedId;
      } else {
        await FavoriteApi.removeFavorite(id);
        _favoriteIds.remove(serviceId);
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
          AirwayText.tr('Could not update favourites. Try again.', 'पसंदीदा सेवाएँ अपडेट नहीं हुईं। फिर कोशिश करें।'),
        )));
      }
    } finally {
      if (mounted) {
        setState(() => _saving.remove(serviceId));
        if (!_favoritesReady && _saving.isEmpty) unawaited(_loadFavorites());
      }
    }
  }

  Future<void> _openServiceId(int id) async {
    final version = _refreshVersion;
    final addressId = _addressId;
    if (_openingService != null || addressId == null) return;
    setState(() => _openingService = id);
    try {
      final service = await CatalogApi.getService(id, addressId: addressId);
      if (!mounted || _tab != 0 || _searching || version != _refreshVersion ||
          ModalRoute.of(context)?.isCurrent != true) return;
      if (!service.isAvailable) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
          AirwayText.tr('Unavailable at this address.', 'इस पते पर उपलब्ध नहीं है।'),
        )));
        return;
      }
      await _openCatalogService(service, addressId);
    } catch (_) {
      if (mounted && version == _refreshVersion && _tab == 0) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
          AirwayText.tr('Could not open this service. Please try again.', 'सेवा नहीं खुली। फिर कोशिश करें।'),
        )));
      }
    } finally {
      if (mounted) setState(() => _openingService = null);
    }
  }

  Future<void> _loadHomeOrders() async {
    if (!mounted) return;
    if (_readingOrders) {
      _repeatOrderRefresh = true;
      return;
    }
    _readingOrders = true;
    try {
      final orders = await BookingApi.listOrders();
      if (!mounted) return;
      final past = <int, _PastService>{};
      final active = <int, Map<String, dynamic>>{};
      final details = <int>{};
      for (final order in orders) {
        final orderId = int.tryParse('${order['id']}');
        if (orderId == null) continue;
        for (final item in (order['items'] as List? ?? []).whereType<Map>()) {
          final title = item['service_title']?.toString().trim() ?? '';
          final status = item['status'];
          if (status == 'completed') {
            final serviceId = int.tryParse('${item['service_id']}');
            if (serviceId != null && title.isNotEmpty && past.length < 5) {
              past.putIfAbsent(serviceId, () => (id: serviceId, title: title));
            }
            continue;
          }
          final bookingId = int.tryParse('${item['booking_id']}');
          if (bookingId == null ||
              !const {'pending', 'confirmed', 'assigned', 'in_progress'}.contains(status)) {
            continue;
          }
          active[bookingId] = {
            'order_id': orderId, 'booking_id': bookingId,
            'service_title': title, 'scheduled_at': item['scheduled_at'],
            'status': status,
          };
          if (status == 'assigned' || status == 'confirmed' || status == 'in_progress') {
            details.add(orderId);
          }
        }
      }
      if (mounted) setState(() => _pastServices = past.values.toList());
      final seenGroups = <int>{};
      // Only the authenticated order detail can authorize a service-start code.
      for (final id in details.take(8)) {
        if (!mounted) return;
        try {
          final detail = await BookingApi.request('/api/v1/bookings/orders/$id/');
          for (final item in (detail['items'] as List? ?? []).whereType<Map>()) {
            final bookingId = int.tryParse('${item['booking_id']}');
            final card = active[bookingId];
            if (card == null || bookingId == null) continue;
            final status = item['booking_status'];
            if (status != 'confirmed' && status != 'assigned' && status != 'in_progress') {
              active.remove(bookingId);
              continue;
            }
            card['status'] = status;
            if (item['worker'] is Map) card['worker'] = item['worker']['name'];
            final otp = item['service_start_otp'];
            if (otp is! Map || status == 'in_progress') continue;
            // Grouped visits share one code. Show and issue it only once.
            final groupId = int.tryParse('${item['appointment_group_id']}');
            if (groupId != null && !seenGroups.add(groupId)) continue;
            card['can_refresh'] = true;
            card['code'] = otp['expired'] == true ? null : otp['code'];
            card['expires_at'] = otp['expires_at'];
            if (otp['available'] == false && otp['code'] == null && mounted) {
              try {
                final issued = await BookingApi.request(
                  '/api/v1/bookings/$bookingId/service-start-otp/',
                  method: 'POST', data: const {},
                );
                card['code'] = issued['code'];
                card['expires_at'] = issued['expires_at'];
              } catch (_) {
                // Keep manual refresh available for this booking.
              }
            }
          }
        } catch (_) {
          // One unavailable detail must not hide other appointments.
        }
      }
      final cards = active.values.toList();
      int priority(Map item) => item['can_refresh'] == true ? 0 :
          item['status'] == 'in_progress' ? 1 : 2;
      cards.sort((a, b) {
        final byStatus = priority(a).compareTo(priority(b));
        if (byStatus != 0) return byStatus;
        return '${a['scheduled_at']}'.compareTo('${b['scheduled_at']}');
      });
      if (mounted) setState(() => _appointmentsOnHome = cards);
    } catch (_) {
      // Existing codes still expire locally if order refresh fails.
    } finally {
      _readingOrders = false;
      if (_repeatOrderRefresh && mounted) {
        _repeatOrderRefresh = false;
        unawaited(_loadHomeOrders());
      }
    }
  }

  Category? _findCatalogCategoryById(List<Category> categories, int id) {
    for (final item in categories) {
      if (item.id == id) return item;
      final nested = _findCatalogCategoryById(item.children, id);
      if (nested != null) return nested;
    }
    return null;
  }

  Future<void> _openCatalogCategory(Category category, int? addressId) async {
    _searchFocus.unfocus();
    var answers = <String, dynamic>{};
    if (category.slug == 'beauty') {
      final audience = await BeautyAudienceScreen.choose(context);
      if (audience == null || !mounted) return;
      answers['beauty_audience'] = audience;
    }
    final categoryIdentity =
        '${category.slug} ${category.title}'.toLowerCase().replaceAll(
          RegExp(r'[^a-z0-9]+'),
          ' ',
        ).trim();
    final isCarWash = categoryIdentity.contains('car wash') ||
        categoryIdentity.replaceAll(' ', '').contains('carwash');

    if (isCarWash) {
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => CarWashVehicleScreen(
            vehicleTypeSteps: {
              for (final child in category.children)
                if (child.slug == 'car' || child.slug == 'bike')
                  child.slug: child.customerFlowSteps,
            },
            onContinue: (vehicleContext, selectedAnswers) async {
              final selectedAnswersCopy = Map<String, dynamic>.from(selectedAnswers);
              final vehicleSlug =
                  selectedAnswersCopy['vehicle_kind']?.toString().toLowerCase() == 'bike'
                      ? 'bike'
                      : 'car';
              final selectedVehicleCategory = category.children
                  .where((child) => child.slug.toLowerCase() == vehicleSlug)
                  .firstOrNull;
              if (selectedVehicleCategory == null) {
                ScaffoldMessenger.of(vehicleContext).showSnackBar(
                  SnackBar(content: Text(AirwayText.tr('The $vehicleSlug service category is not configured yet.', '$vehicleSlug सेवा श्रेणी अभी कॉन्फ़िगर नहीं है।'))),
                );
                return;
              }

              try {
                final filteredRoots = await CatalogApi.listCategories(
                  addressId: addressId,
                  categoryAnswers: selectedAnswersCopy,
                );
                Category? findCategory(List<Category> items, int id) {
                  for (final item in items) {
                    if (item.id == id) return item;
                    final nested = findCategory(item.children, id);
                    if (nested != null) return nested;
                  }
                  return null;
                }

                final filteredVehicleCategory =
                    findCategory(filteredRoots, selectedVehicleCategory.id) ??
                    selectedVehicleCategory;
                final categoriesToShow = filteredVehicleCategory.children;
                if (categoriesToShow.isEmpty) {
                  ScaffoldMessenger.of(vehicleContext).showSnackBar(
                    SnackBar(content: Text(AirwayText.tr('No service categories are configured for $vehicleSlug yet.', '$vehicleSlug के लिए सेवा श्रेणियाँ अभी उपलब्ध नहीं हैं।'))),
                  );
                  return;
                }

                if (!vehicleContext.mounted) return;
                Navigator.of(vehicleContext).pushReplacement<void, void>(
                  MaterialPageRoute(
                    builder: (_) => ServiceCategoriesScreen(
                      initialCategories: categoriesToShow,
                      addressId: addressId,
                      title: filteredVehicleCategory.title,
                      initialAnswers: selectedAnswersCopy,
                    ),
                  ),
                );
              } catch (e) {
                if (!vehicleContext.mounted) return;
                ScaffoldMessenger.of(vehicleContext).showSnackBar(
                  SnackBar(content: Text(AirwayText.tr('Could not load matching vehicle categories: $e', 'वाहन की संबंधित श्रेणियाँ लोड नहीं हो सकीं: $e'))),
                );
              }
            },
          ),
        ),
      );
      return;
    }

    if (category.customerFlowSteps.isNotEmpty) {
      // Keep personalisation visible while resolving the selected branch.
      // Replace this route only when the destination is ready.
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => CategoryDecisionScreen(
            categoryTitle: category.title,
            steps: category.customerFlowSteps,
            onContinue: (flowContext, selected) async {
              final routeAnswers = Map<String, dynamic>.from(selected);
              final nextCategorySlug =
                  routeAnswers.remove('__next_category_slug')?.toString().trim();
              final nextCategoryId = int.tryParse(
                routeAnswers.remove('__next_category_id')?.toString() ?? '',
              );

              Category routedCategory = category;
              try {
                if (nextCategoryId != null ||
                    (nextCategorySlug != null && nextCategorySlug.isNotEmpty)) {
                  final targets = category.children.where((child) {
                    if (nextCategoryId != null) return child.id == nextCategoryId;
                    return child.slug.toLowerCase() == nextCategorySlug!.toLowerCase();
                  }).toList();
                  if (targets.length != 1) {
                    ScaffoldMessenger.of(flowContext).showSnackBar(
                      const SnackBar(
                        content: Text(
                          'The next category is not configured correctly. Please contact support.',
                        ),
                      ),
                    );
                    return;
                  }
                  routedCategory = targets.first;
                }

                final freshRoots = await CatalogApi.listCategories(
                  addressId: addressId,
                  audience: routeAnswers['beauty_audience']?.toString(),
                );
                if (nextCategoryId != null ||
                    (nextCategorySlug != null && nextCategorySlug.isNotEmpty)) {
                  routedCategory =
                      _findCatalogCategoryById(freshRoots, routedCategory.id) ??
                          routedCategory;
                }

                if (!flowContext.mounted) return;
                final Widget destination = routedCategory.children.isNotEmpty
                    ? ServiceCategoriesScreen(
                        initialCategories: routedCategory.children,
                        addressId: addressId,
                        title: routedCategory.title,
                        initialAnswers: routeAnswers,
                      )
                    : ServiceListScreen(
                        categoryId: routedCategory.id,
                        categoryTitle: routedCategory.title,
                        addressId: addressId,
                        initialAnswers: routeAnswers,
                      );

                Navigator.of(flowContext).pushReplacement<void, void>(
                  MaterialPageRoute(builder: (_) => destination),
                );
              } catch (e) {
                if (!flowContext.mounted) return;
                ScaffoldMessenger.of(flowContext).showSnackBar(
                  SnackBar(
                    content: Text(
                      'Could not load the selected service category. Please try again. ($e)',
                    ),
                  ),
                );
              }
            },
          ),
        ),
      );
      return;
    }

    if (!mounted) return;
    if (category.children.isNotEmpty) {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => ServiceCategoriesScreen(
            initialCategories: category.children,
            addressId: addressId,
            title: category.title,
            initialAnswers: answers,
          ),
        ),
      );
      _syncHomeAfterNavigation();
      return;
    }
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => ServiceListScreen(
          categoryId: category.id,
          categoryTitle: category.title,
          addressId: addressId,
          initialAnswers: answers,
        ),
      ),
    );
    _syncHomeAfterNavigation();
  }

  Category? _rootCategoryForService(int categoryId) {
    bool containsCategory(Category category) {
      if (category.id == categoryId) return true;
      return category.children.any(containsCategory);
    }
    for (final root in _catalogCategories) {
      if (containsCategory(root)) return root;
    }
    return null;
  }

  Future<void> _openCatalogService(Service service, int? addressId) async {
    _searchFocus.unfocus();
    var answers = <String, dynamic>{};
    final root = _rootCategoryForService(service.categoryId);
    if (root?.slug == 'beauty') {
      final audience = await BeautyAudienceScreen.choose(context);
      if (audience == null || !mounted) return;
      if (!BeautyAudience.includes(
        selected: audience,
        serviceAudience: service.audience,
      )) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              service.audience == 'men'
                  ? 'This service is listed under Men. Choose Men to continue.'
                  : 'This service is listed under Women. Choose Women to continue.',
            ),
          ),
        );
        return;
      }
      answers['beauty_audience'] = audience;
    } else if (root != null && root.customerFlowSteps.isNotEmpty) {
      final selected = await Navigator.push<Map<String, dynamic>>(
        context,
        MaterialPageRoute(
          builder: (_) => CategoryDecisionScreen(
            categoryTitle: root.title,
            steps: root.customerFlowSteps,
          ),
        ),
      );
      if (selected == null || !mounted) return;
      answers = selected;
    }
    if (!mounted) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => catalog.ServiceDetailScreen(
          serviceId: service.id,
          addressId: addressId,
          initialAnswers: answers,
        ),
      ),
    );
    _syncHomeAfterNavigation();
  }

  void _syncHomeAfterNavigation() {
    if (!mounted) return;
    unawaited(_loadFavorites());
    unawaited(CustomerCartState.refresh());
    unawaited(_loadHomeOrders());
  }

  Future<void> _loadCustomerName() async {
    try {
      final response = await LocationApi.request('/api/v1/auth/me/');
      if (!mounted || response is! Map) return;
      final data = response['user'] is Map
          ? Map<String, dynamic>.from(response['user'] as Map)
          : Map<String, dynamic>.from(response);
      if (mounted) setState(() => _accountData = data);
      final fullName = '${data['full_name'] ?? data['name'] ?? ''}'.trim();
      final firstName = '${data['first_name'] ?? ''}'.trim();
      final username = '${data['username'] ?? ''}'.trim();
      final name = fullName.isNotEmpty
          ? fullName
          : firstName.isNotEmpty
          ? firstName
          : username;
      if (name.isNotEmpty) {
        setState(() => _customerName = name.split(RegExp(r'\s+')).first);
      }

      // Worker application state is supplied by the authenticated /me/ API.
      final workerProfile = response['worker_profile'];
      final applicationStatus = response['worker_application_status'];
      final profile = workerProfile is Map
          ? Map<String, dynamic>.from(workerProfile)
          : null;
      final application = applicationStatus is Map
          ? Map<String, dynamic>.from(applicationStatus)
          : null;
      if (mounted) {
        setState(() {
          _workerProfile = profile;
          _workerStatus =
              profile?['status']?.toString() ??
              application?['status']?.toString();
          _workerRejectionReason =
              profile?['rejection_reason']?.toString() ??
              application?['rejection_reason']?.toString();
        });
      }
    } catch (_) {
      // The home screen remains usable if the profile endpoint is temporarily unavailable.
    }
  }

  Future<void> _editAccountProfile() async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const AccountProfileScreen()),
    );
    if (changed == true && mounted) await _loadCustomerName();
  }

  Future<void> _openNotificationPreferences() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => const NotificationPreferencesScreen()),
    );
  }

  Future<void> _loadNearbyWorkers(String addressId) async {
    final version = _refreshVersion;
    if (mounted) {
      setState(() {
        _workersLoading = true;
        _workersError = null;
      });
    }
    try {
      final response = await LocationApi.request(
        '/api/v1/workers/nearby/?address_id=$addressId',
      );
      final raw = response is List
          ? response
          : response is Map
          ? response['results']
          : null;
      if (raw is! List)
        throw const FormatException('Unexpected worker response');
      final workers = raw
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      final message = response is Map ? response['message']?.toString() : null;
      if (mounted && version == _refreshVersion)
        setState(() {
          _nearbyWorkers = workers;
          _workersMessage = message;
        });
    } catch (_) {
      if (mounted && version == _refreshVersion)
        setState(() {
          _nearbyWorkers = [];
          _workersError = 'Nearby partner availability could not be loaded.';
          _workersMessage = null;
        });
    } finally {
      if (mounted && version == _refreshVersion) setState(() => _workersLoading = false);
    }
  }

  Future<void> _switchToWorkerMode() async {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(AirwayText.tr('Switching to Worker mode...', 'वर्कर मोड पर जा रहे हैं...'))),
    );
    try {
      await WorkerAppApi.switchToWorkerMode(
        accessToken:
            (await SecureSessionStorage.readSession())?.accessToken ?? '',
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Successfully switched to Worker mode!', 'वर्कर मोड सफलतापूर्वक चालू हो गया!'))),
      );
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const WorkerDashboardScreen()),
        (route) => false,
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(AirwayText.tr('Failed to switch mode: $e', 'मोड बदलना विफल: $e'))));
    }
  }

  Future<void> _goToWorkerApplication() async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const WorkerApplicationScreen()),
    );
    if (mounted) await _refresh();
  }

  Future<void> _viewWorkerStatus() async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const WorkerApplicationScreen()),
    );
    if (mounted) await _refresh();
  }

  Future<void> _selectAddress() async {
    if (_searching) _selectTab(0);
    _searchFocus.unfocus();
    await chooseServiceAddress(context, current: _active);
    // Editing, deleting or setting a default can also end with the back button.
    if (mounted) await _refresh();
  }

  Future<void> _logout() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(AirwayText.tr('Log out?', 'लॉग आउट करें?')),
        content: Text(AirwayText.tr('You can sign in again using your mobile number.', 'आप अपने मोबाइल नंबर से फिर से लॉगिन कर सकते हैं।')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(AirwayText.tr('Cancel', 'रद्द करें')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(AirwayText.tr('Log out', 'लॉग आउट')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await PushNotificationService.unregisterCurrentDevice();
    } catch (_) {
      // Continue logout even if the push service is temporarily unavailable.
    }
    await SecureSessionStorage.clearSession();
    CustomerCartState.itemCount.value = 0;
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const WelcomeScreen()),
      (_) => false,
    );
  }

  void _openAllServices() => _selectTab(1);

  void _selectTab(int index) {
    if (index == 0 && _tab == 0 && !_searching && _homeScroll.hasClients) {
      final duration = LocationLook.motion(context, 300);
      if (duration == Duration.zero) {
        _homeScroll.jumpTo(0);
      } else {
        _homeScroll.animateTo(0, duration: duration, curve: Curves.easeOutCubic);
      }
    }
    if (_searching && _homeScroll.hasClients) _homeScroll.jumpTo(0);
    final returning = index == 0 && _tab != 0;
    _searchFocus.unfocus();
    _search.clear();
    setState(() {
      _tab = index;
      _query = '';
      _searching = false;
    });
    if (returning) _syncHomeAfterNavigation();
  }

  void _remember(String text) {
    final term = text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (term.isEmpty || term.length > 80) return;
    _recentTerms.removeWhere((s) => s.toLowerCase() == term.toLowerCase());
    _recentTerms.insert(0, term);
    if (_recentTerms.length > 5) _recentTerms.removeLast();
  }

  void _searchFor(String term) {
    _search.value = TextEditingValue(
      text: term, selection: TextSelection.collapsed(offset: term.length),
    );
    if (term.isEmpty) {
      _searchFocus.requestFocus();
    } else {
      _remember(term);
      _searchFocus.unfocus();
    }
    setState(() {
      _searching = true;
      _query = term;
    });
  }

  @override
  Widget build(BuildContext context) {
    final active = _active;
    final t = AirwayText.tr;
    final ready = !_loading && _error == null && active != null && _addressId != null;
    final narrow = MediaQuery.sizeOf(context).width < 360 ||
        MediaQuery.textScalerOf(context).scale(12) > 15;
    return PopScope(
      canPop: _tab == 0 && !_searching,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _selectTab(0);
      },
      child: Scaffold(
        backgroundColor: _Ui.bg,
        bottomNavigationBar: !ready || _searching ? null : NavigationBar(
          height: narrow ? 76 : 68,
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.transparent,
          indicatorColor: _Ui.pale,
          selectedIndex: _tab,
          labelBehavior: narrow ? NavigationDestinationLabelBehavior.onlyShowSelected
              : NavigationDestinationLabelBehavior.alwaysShow,
          onDestinationSelected: _selectTab,
          destinations: [
            NavigationDestination(
              icon: const Icon(Icons.home_outlined),
              selectedIcon: const Icon(Icons.home_rounded, color: LocationLook.forest),
              label: t('Home', 'होम'),
            ),
            NavigationDestination(
              icon: const Icon(Icons.grid_view_outlined),
              selectedIcon: const Icon(Icons.grid_view_rounded, color: LocationLook.forest),
              label: t('Services', 'सेवाएँ'),
            ),
            NavigationDestination(
              icon: const Icon(Icons.calendar_month_outlined),
              selectedIcon: const Icon(Icons.calendar_month_rounded, color: LocationLook.forest),
              label: t('Bookings', 'बुकिंग'),
            ),
            NavigationDestination(
              icon: const Icon(Icons.account_balance_wallet_outlined),
              selectedIcon: const Icon(Icons.account_balance_wallet_rounded, color: LocationLook.forest),
              label: t('Wallet', 'वॉलेट'),
            ),
            NavigationDestination(
              icon: const Icon(Icons.person_outline_rounded),
              selectedIcon: const Icon(Icons.person_rounded, color: LocationLook.forest),
              label: t('Profile', 'प्रोफ़ाइल'),
            ),
          ],
        ),
        body: SafeArea(
          child: _loading
              ? _skeleton()
              : _error != null
              ? _status(Icons.wifi_off_rounded, _error!, t('Retry', 'फिर कोशिश करें'), _refresh)
              : active == null || _addressId == null
              ? _status(
                  Icons.add_location_alt_outlined,
                  t('Add a service address to get started.', 'शुरू करने के लिए सेवा का पता जोड़ें।'),
                  t('Choose location', 'लोकेशन चुनें'),
                  _selectAddress,
                )
              : Stack(fit: StackFit.expand, children: [
                  // Keep the Home scroll position, but fetch other tabs on demand.
                  Offstage(
                    offstage: _tab != 0,
                    child: TickerMode(enabled: _tab == 0, child: _home(active)),
                  ),
                  if (_tab == 1) ServiceCategoriesScreen(
                    title: t('Services', 'सेवाएँ'),
                    initialCategories: _catalogCategories.isEmpty ? null : _catalogCategories,
                    addressId: _addressId,
                  ),
                  if (_tab == 2) _bookings(),
                  if (_tab == 3) const WalletScreen(),
                  if (_tab == 4) _profile(active),
                ]),
        ),
      ),
    );
  }

  Widget _status(
    IconData icon,
    String message,
    String action,
    VoidCallback callback,
  ) => Center(
    child: Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: _Ui.green, size: 52),
          const SizedBox(height: 14),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(color: _Ui.sub, height: 1.5),
          ),
          const SizedBox(height: 16),
          FilledButton(onPressed: callback, child: Text(action)),
        ],
      ),
    ),
  );

  Widget _skeleton() => ListView(
    padding: const EdgeInsets.all(18),
    children: [
      const Row(children: [
        Expanded(flex: 2, child: _PulseBlock(height: 42)),
        Spacer(),
        Expanded(child: _PulseBlock(height: 42)),
      ]),
      for (final h in [36.0, 54.0, 182.0, 24.0]) ...[
        const SizedBox(height: 18),
        _PulseBlock(height: h),
      ],
      for (var row = 0; row < 2; row++) ...[
        const SizedBox(height: 18),
        Row(children: [
          for (var column = 0; column < 4; column++) ...[
            if (column != 0) const SizedBox(width: 12),
            const Expanded(child: _PulseBlock(height: 80)),
          ],
        ]),
      ],
    ],
  );

  Future<void> _refreshServiceStartOtp(int bookingId) async {
    try {
      await BookingApi.request(
        '/api/v1/bookings/$bookingId/service-start-otp/',
        method: 'POST',
        data: const {},
      );
      await _loadHomeOrders();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Could not refresh the OTP. Try again.', 'OTP अपडेट नहीं हुआ। फिर कोशिश करें।'))),
      );
    }
  }

  Widget _home(Map<String, dynamic> address) {
    final t = AirwayText.tr;
    final addressId = _addressId;
    final suggestions = <String>{
      ..._catalogCategories.map((c) => c.displayTitle),
      ..._popularCatalogServices.map((s) => s.displayTitle),
    }.where((s) => s.trim().isNotEmpty).take(6).toList();
    final query = _query.trim().toLowerCase();
    bool matches(Category c) =>
        c.title.toLowerCase().contains(query) ||
        c.titleHi?.toLowerCase().contains(query) == true ||
        c.children.any(matches);
    final related = query.isEmpty ? const <Category>[] : _catalogCategories.where(matches).toList();
    final hasWorkerStatus = const {'pending', 'approved', 'rejected'}.contains(_workerStatus);
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: RefreshIndicator(
          onRefresh: _refresh, color: _Ui.green,
          notificationPredicate: (n) => !_searching && n.depth == 0,
          child: ListView(
            controller: _homeScroll,
            physics: const AlwaysScrollableScrollPhysics(),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.only(bottom: 28),
            children: [
              _homeHeader(address, suggestions),
              if (_searching) ...[
                if (query.isEmpty) ...[
                  if (_recentTerms.isNotEmpty) ...[
                    _sectionTitle(t('Recent searches', 'हाल की खोजें'),
                        action: t('Clear', 'हटाएँ'), onTap: () => setState(_recentTerms.clear)),
                    _terms(_recentTerms, Icons.history_rounded),
                  ],
                  if (suggestions.isNotEmpty) ...[
                    _sectionTitle(t('Try searching for', 'ये सेवाएँ खोजें')),
                    _terms(suggestions, Icons.search_rounded),
                  ],
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                    child: OutlinedButton.icon(
                      onPressed: _openAllServices, icon: const Icon(Icons.grid_view_rounded),
                      label: Text(t('Browse all services', 'सभी सेवाएँ देखें')),
                    ),
                  ),
                ] else ...[
                  const SizedBox(height: 18),
                  _ServiceMatches(
                    key: ValueKey(addressId), addressId: addressId,
                    query: query, hasCategories: related.isNotEmpty,
                    onPick: (service) {
                      _remember(_query);
                      _openCatalogService(service, addressId);
                    },
                  ),
                  if (related.isNotEmpty) ...[
                    _sectionTitle(t('Related categories', 'संबंधित श्रेणियाँ')),
                    _categoryGrid(related, addressId),
                  ],
                ],
              ] else ...[
                if (_appointmentsOnHome.isNotEmpty) _appointments(),
                if (hasWorkerStatus)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
                    child: _buildWorkerHomeStatusCard(),
                  ),
                if (_homeBanners.isNotEmpty || _catalogCategories.isNotEmpty)
                  _offers(addressId),
                _sectionTitle(t('Explore services', 'सेवाएँ देखें'),
                    action: t('View all', 'सभी देखें'), onTap: _openAllServices),
                if (_catalogCategories.isNotEmpty)
                  _categoryGrid(_catalogCategories.take(8).toList(), addressId)
                else
                  ListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 18),
                    leading: Icon(_catalogError != null ? Icons.cloud_off_outlined : Icons.place_outlined),
                    title: Text(_catalogError ?? t('No services at this address yet.',
                        'इस पते पर अभी सेवाएँ उपलब्ध नहीं हैं।')),
                    trailing: TextButton(
                      onPressed: _catalogError != null ? _refresh : _selectAddress,
                      child: Text(_catalogError != null ? t('Retry', 'फिर कोशिश करें') : t('Change', 'बदलें')),
                    ),
                  ),
                if (_pastServices.isNotEmpty) ...[
                  _sectionTitle(t('Book again', 'फिर से बुक करें')),
                  _repeatStrip(),
                ],
                if (_popularCatalogServices.isNotEmpty) ...[
                  _sectionTitle(t('Popular near you', 'आपके पास लोकप्रिय'),
                      action: t('View all', 'सभी देखें'), onTap: _openAllServices),
                  _popularStrip(addressId),
                ],
                _nearbyWorkersSection(),
                _referralCard(),
                _trustStrip(),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _homeHeader(Map<String, dynamic> address, List<String> suggestions) {
    final t = AirwayText.tr;
    final hour = DateTime.now().hour;
    final greeting = hour < 12 ? 'Good morning' : hour < 17 ? 'Good afternoon' : 'Good evening';
    final name = _customerName == 'there' || _customerName.isEmpty ? '' : ', $_customerName';
    final summary = addressText(address, landmark: false);
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 6, 18, 16),
      decoration: const BoxDecoration(gradient: LinearGradient(
        begin: Alignment.topCenter, end: Alignment.bottomCenter,
        colors: [LocationLook.paper, Color(0xFFF0F6F0), Colors.white],
      )),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Expanded(child: Align(
            alignment: Alignment.centerLeft,
            child: SizedBox(
              width: 138, height: 54,
              child: FittedBox(alignment: Alignment.centerLeft, child: SizedBox(
                width: 190, height: 80, child: _AnimatedAirwayBrand(),
              )),
            ),
          )),
          const Material(
            color: Colors.white, shape: CircleBorder(),
            child: NotificationBellButton(color: LocationLook.forest),
          ),
          const SizedBox(width: 10),
          Material(
            color: Colors.white, shape: const CircleBorder(),
            child: CustomerCartBadge(
              color: LocationLook.forest,
              onTap: () async {
                _searchFocus.unfocus();
                await Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => const CustomerCartScreen(),
                ));
                if (mounted) {
                  unawaited(CustomerCartState.refresh());
                  unawaited(_loadHomeOrders());
                }
              },
            ),
          ),
        ]),
        Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: _selectAddress,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 46),
              child: Row(children: [
                Icon(addressIcon(address['label']), size: 21, color: LocationLook.forest),
                const SizedBox(width: 7),
                Text(addressLabel(address['label']), style: const TextStyle(
                  color: LocationLook.forest, fontSize: 14, fontWeight: FontWeight.w800,
                )),
                const Padding(padding: EdgeInsets.symmetric(horizontal: 7),
                    child: Text('·', style: TextStyle(color: LocationLook.muted, fontWeight: FontWeight.bold))),
                Expanded(child: Text(
                  summary.isEmpty ? t('Select address', 'पता चुनें') : summary,
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: LocationLook.muted, fontSize: 13),
                )),
                const Icon(Icons.expand_more_rounded, color: LocationLook.forest),
              ]),
            ),
          ),
        ),
        if (!_searching) ...[
          const SizedBox(height: 4),
          Text(t('$greeting$name!', 'नमस्ते$name!'), maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: LocationLook.forest, fontSize: 25,
                  fontWeight: FontWeight.w800, letterSpacing: -.7, height: 1.25)),
          const SizedBox(height: 14),
        ],
        AnimatedContainer(
          duration: LocationLook.motion(context),
          decoration: BoxDecoration(
            color: Colors.white, borderRadius: BorderRadius.circular(18),
            border: Border.all(color: _searching ? LocationLook.forest : LocationLook.outline),
            boxShadow: const [BoxShadow(color: Color(0x0F163E32), blurRadius: 18, offset: Offset(0, 6))],
          ),
          child: Row(children: [
            if (_searching)
              IconButton(
                tooltip: t('Close search', 'खोज बंद करें'),
                onPressed: () => _selectTab(0),
                icon: const Icon(Icons.arrow_back_rounded, color: LocationLook.forest),
              )
            else
              const Padding(padding: EdgeInsets.only(left: 15, right: 10),
                child: Icon(Icons.search_rounded, size: 25, color: LocationLook.forest)),
            Expanded(key: const ValueKey('search-field'), child: Stack(alignment: Alignment.centerLeft, children: [
              if (!_searching && _query.isEmpty)
                IgnorePointer(child: _SearchHint(examples: suggestions)),
              Semantics(
                label: t('Search services', 'सेवाएँ खोजें'),
                child: TextField(
                  key: const ValueKey('home-service-search'),
                  controller: _search, focusNode: _searchFocus,
                  textInputAction: TextInputAction.search,
                  onTap: () {
                    if (_homeScroll.hasClients) _homeScroll.jumpTo(0);
                    if (!_searching) setState(() => _searching = true);
                  },
                  onChanged: (v) => setState(() {
                    _searching = true;
                    _query = v;
                  }),
                  onSubmitted: _searchFor,
                  decoration: InputDecoration(
                    isCollapsed: true, filled: false,
                    contentPadding: const EdgeInsets.symmetric(vertical: 16),
                    border: InputBorder.none, enabledBorder: InputBorder.none, focusedBorder: InputBorder.none,
                    hintText: _searching ? t('Search services', 'सेवाएँ खोजें') : null,
                  ),
                ),
              ),
            ])),
            if (_query.isNotEmpty)
              IconButton(
                tooltip: t('Clear search', 'खोज मिटाएँ'),
                onPressed: () => _searchFor(''),
                icon: const Icon(Icons.close_rounded),
              )
            else if (!_searching)
              IconButton(
                tooltip: t('Browse services', 'सभी सेवाएँ देखें'),
                onPressed: _openAllServices,
                icon: const Icon(Icons.grid_view_rounded, size: 21, color: _Ui.green),
              )
            else
              const SizedBox(width: 12),
          ]),
        ),
      ]),
    );
  }

  Widget _terms(List<String> terms, IconData icon) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 18),
    child: Wrap(spacing: 8, runSpacing: 6, children: [
      for (final term in terms)
        ActionChip(
          onPressed: () => _searchFor(term),
          avatar: Icon(icon, size: 17, color: _Ui.green),
          label: Text(term, maxLines: 1, overflow: TextOverflow.ellipsis),
          backgroundColor: LocationLook.paper,
          side: const BorderSide(color: LocationLook.outline),
        ),
    ]),
  );

  Widget _sectionTitle(String title, {String? action, VoidCallback? onTap}) => Padding(
    padding: EdgeInsets.fromLTRB(18, action == null ? 22 : 10, 14, action == null ? 12 : 4),
    child: Row(children: [
      Expanded(child: Text(title, style: LocationLook.title)),
      if (action != null)
        TextButton(onPressed: onTap, child: Text(action, style: const TextStyle(
          color: _Ui.green, fontSize: 13, fontWeight: FontWeight.w700,
        ))),
    ]),
  );

  Widget _categoryGrid(List<Category> categories, int? addressId) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 18),
    child: LayoutBuilder(builder: (context, box) {
      final scaled = MediaQuery.textScalerOf(context).scale(12);
      final columns = (box.maxWidth / math.max(68.0, scaled * 5.4))
          .floor().clamp(2, box.maxWidth < 500 ? 4 : 6);
      final width = ((box.maxWidth - (columns - 1) * 10) / columns).floorToDouble();
      return Wrap(spacing: 10, runSpacing: 16, children: [
        for (final category in categories)
          SizedBox(key: ValueKey(category.id), width: width, child: _CategoryTile(
            category: category,
            onTap: () {
              if (_searching) _remember(_query);
              _openCatalogCategory(category, addressId);
            },
          )),
      ]);
    }),
  );

  Widget _appointments() {
    final t = AirwayText.tr;
    final count = _appointmentsOnHome.length;
    final shown = _appointmentsOnHome.where((card) =>
        card == _appointmentsOnHome.first || card['can_refresh'] == true).toList();
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
      child: Column(children: [
        for (final card in shown)
          _Appointment(
            key: ValueKey(card['booking_id']), data: card,
            refresh: () => _refreshServiceStartOtp(card['booking_id'] as int),
            open: () async {
              await Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => CustomerOrderScreen(orderId: card['order_id'] as int),
              ));
              if (mounted) await _loadHomeOrders();
            },
          ),
        if (count > shown.length)
          TextButton(
            onPressed: () => _selectTab(2),
            child: Text(t('See all bookings', 'सभी बुकिंग देखें')),
          ),
      ]),
    );
  }

  Widget _offers(int? addressId) {
    final t = AirwayText.tr;
    final slides = <_Spotlight>[];
    for (final banner in _homeBanners) {
      final service = banner.linkServiceId;
      slides.add(_Spotlight(
        title: banner.title.trim().isEmpty ? t('Services at home', 'घर पर सेवाएँ') : banner.title,
        label: t('FEATURED', 'खास पेशकश'),
        image: banner.image?.isNotEmpty == true
            ? banner.image : _photoForBanner(banner.title, slides.length),
        action: service == null ? t('Explore', 'देखें') : t('Book now', 'बुक करें'),
        busy: service != null && service == _openingService,
        onTap: service == null ? _openAllServices : () => _openServiceId(service),
      ));
    }
    if (slides.isEmpty) {
      for (final c in _catalogCategories.take(3)) {
        slides.add(_Spotlight(
          title: c.displayTitle,
          label: t('AT YOUR DOORSTEP', 'आपके घर पर'),
          image: c.image?.isNotEmpty == true ? c.image :
              CatalogCategoryImageResolver.forCategory(slug: c.slug, title: c.title),
          action: t('Explore', 'देखें'), busy: false,
          onTap: () => _openCatalogCategory(c, addressId),
        ));
      }
    }
    return _Spotlights(
      key: ValueKey('offers-$addressId-${_homeBanners.isEmpty}-${slides.length}'),
      slides: slides,
    );
  }

  Widget _popularStrip(int? addressId) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.symmetric(horizontal: 18),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (final service in _popularCatalogServices.take(10))
        Padding(
          padding: const EdgeInsets.only(right: 12),
          child: _PopularService(
            service: service,
            saved: _favoriteIds.containsKey(service.id),
            saving: _saving.contains(service.id),
            onSave: () => _toggleFavorite(service.id),
            onOpen: () => _openCatalogService(service, addressId),
          ),
        ),
    ]),
  );

  Widget _repeatStrip() => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.symmetric(horizontal: 18),
    child: Row(children: [
      for (final service in _pastServices)
        Padding(
          padding: const EdgeInsets.only(right: 10),
          child: ActionChip(
            onPressed: () => _openServiceId(service.id),
            avatar: _openingService == service.id
                ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.replay_rounded, color: LocationLook.forest, size: 19),
            label: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 195),
              child: Text(service.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            backgroundColor: _Ui.pale, side: BorderSide.none,
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
          ),
        ),
    ]),
  );

  Widget _referralCard() => Padding(
    padding: const EdgeInsets.fromLTRB(18, 22, 18, 0),
    child: Material(
      color: LocationLook.forest, borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const AccountReferralsScreen()),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
        leading: const Icon(Icons.card_giftcard_rounded, color: LocationLook.honey, size: 29),
        title: Text(AirwayText.tr('Invite a friend', 'दोस्त को आमंत्रित करें'),
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
        subtitle: Text(AirwayText.tr('See referral details', 'रेफ़रल की जानकारी देखें'),
            style: const TextStyle(color: Color(0xFFD9E8DE), fontSize: 13)),
        trailing: const Icon(Icons.arrow_forward_rounded, color: Colors.white),
      ),
    ),
  );

  Widget _nearbyWorkersSection() => Padding(
    padding: const EdgeInsets.only(top: 4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _heading(
          AirwayText.tr('Professionals near you', 'आपके पास प्रोफ़ेशनल'),
          AirwayText.tr('Online in your service area', 'आपके क्षेत्र में अभी ऑनलाइन'),
        ),
        if (_workersLoading)
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 4, 20, 8),
            child: LinearProgressIndicator(minHeight: 3),
          )
        else if (_workersError != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    AirwayText.tr('Could not load nearby professionals.', 'आस-पास के प्रोफ़ेशनल लोड नहीं हुए।'),
                    style: TextStyle(color: _Ui.sub, fontSize: 12),
                  ),
                ),
                TextButton(
                  onPressed: () {
                    final id = _active?['id'];
                    if (id != null) _loadNearbyWorkers(id.toString());
                  },
                  child: Text(AirwayText.tr('Retry', 'फिर कोशिश करें')),
                ),
              ],
            ),
          )
        else if (_nearbyWorkers.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: _Ui.line),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.support_agent_rounded,
                    color: _Ui.green,
                    size: 30,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      _workersMessage ?? AirwayText.tr('No professionals are online nearby right now.', 'अभी आस-पास कोई प्रोफ़ेशनल ऑनलाइन नहीं है।'),
                      style: const TextStyle(
                        color: _Ui.sub,
                        fontSize: 12,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          )
        else
          SizedBox(
            height: 150.0 + math.max(0.0, MediaQuery.textScalerOf(context).scale(12) - 12) * 6,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              scrollDirection: Axis.horizontal,
              itemCount: _nearbyWorkers.length,
              separatorBuilder: (_, __) => const SizedBox(width: 12),
              itemBuilder: (context, index) {
                final worker = _nearbyWorkers[index];
                final services = worker['services'] is List
                    ? (worker['services'] as List)
                          .map((e) => e.toString())
                          .join(' · ')
                    : 'Home services';
                final rating = double.tryParse('${worker['rating'] ?? ''}');
                return Container(
                  width: 215,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: _Ui.line),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          CircleAvatar(
                            backgroundColor: _Ui.pale,
                            child: const Icon(
                              Icons.person_rounded,
                              color: _Ui.green,
                            ),
                          ),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Text(
                              '${worker['name'] ?? 'Verified partner'}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: _Ui.ink,
                                fontWeight: FontWeight.w800,
                                fontSize: 13,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Container(
                            width: 7,
                            height: 7,
                            decoration: const BoxDecoration(
                              color: Color(0xFF20B779),
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 5),
                          Text(
                            AirwayText.tr('Online', 'ऑनलाइन'),
                            style: TextStyle(
                              color: Color(0xFF159A64),
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          if (rating != null && rating > 0) ...[
                            const Spacer(),
                            const Icon(
                              Icons.star_rounded,
                              size: 15,
                              color: Color(0xFFFFB020),
                            ),
                            Text(
                              rating.toStringAsFixed(1),
                              style: const TextStyle(
                                color: _Ui.ink,
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ],
                      ),
                      const Spacer(),
                      Text(
                        services,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: _Ui.sub,
                          fontSize: 11.5,
                          height: 1.25,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
      ],
    ),
  );

  Widget _heading(String title, String subtitle) => Padding(
    padding: const EdgeInsets.fromLTRB(18, 22, 18, 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: LocationLook.title),
        const SizedBox(height: 3),
        Text(subtitle, style: const TextStyle(fontSize: 12.5, color: _Ui.sub)),
      ],
    ),
  );

  Widget _trustStrip() => Padding(
    padding: const EdgeInsets.fromLTRB(18, 20, 18, 0),
    child: Container(
      decoration: BoxDecoration(
        color: _Ui.pale,
        borderRadius: BorderRadius.circular(20),
      ),
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 5),
      child: Row(
        children: [
          _trustItem(Icons.location_on_outlined, AirwayText.tr('Local services', 'स्थानीय सेवाएँ')),
          _trustItem(Icons.receipt_long_outlined, AirwayText.tr('Clear pricing', 'स्पष्ट कीमतें')),
          _trustItem(Icons.support_agent_outlined, AirwayText.tr('Support', 'सहायता')),
        ],
      ),
    ),
  );

  Widget _trustItem(IconData icon, String title) => Expanded(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, color: _Ui.green, size: 25),
        const SizedBox(height: 6),
        Text(
          title,
          textAlign: TextAlign.center,
          maxLines: 2,
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: _Ui.ink,
          ),
        ),
      ],
    ),
  );

  String _photoForBanner(String title, int index) {
    final value = title.toLowerCase();
    if (value.contains('repair') || value.contains('electric')) {
      return 'https://images.unsplash.com/photo-1621905251189-08b45d6a269e?auto=format&fit=crop&w=1400&q=88';
    }
    if (value.contains('garden') || value.contains('plant')) {
      return 'https://images.unsplash.com/photo-1416879595882-3373a0480b5b?auto=format&fit=crop&w=1400&q=88';
    }
    if (value.contains('sofa') || value.contains('furniture')) {
      return 'https://images.unsplash.com/photo-1555041469-a586c61ea9bc?auto=format&fit=crop&w=1400&q=88';
    }
    if (value.contains('beauty') || value.contains('salon')) {
      return 'https://images.unsplash.com/photo-1560066984-138dadb4c035?auto=format&fit=crop&w=1400&q=88';
    }
    if (value.contains('car')) {
      return 'https://images.unsplash.com/photo-1607860108855-64acf2078ed9?auto=format&fit=crop&w=1400&q=88';
    }
    if (value.contains('clean') || value.contains('home')) {
      return 'https://images.unsplash.com/photo-1581578731548-c64695cc6952?auto=format&fit=crop&w=1400&q=88';
    }
    const defaults = [
      'https://images.unsplash.com/photo-1581578731548-c64695cc6952?auto=format&fit=crop&w=1400&q=88',
      'https://images.unsplash.com/photo-1621905251189-08b45d6a269e?auto=format&fit=crop&w=1400&q=88',
      'https://images.unsplash.com/photo-1416879595882-3373a0480b5b?auto=format&fit=crop&w=1400&q=88',
    ];
    return defaults[index % defaults.length];
  }

  Widget _bookings() => BookingListScreen(
    onBookNew: () => _selectTab(0),
    onBack: () => _selectTab(0),
  );

  Widget _profile(Map<String, dynamic> address) {
    final hi = AirwayLocale.current.languageCode == 'hi';
    final account = _accountData ?? const <String, dynamic>{};
    final name = account['name']?.toString().trim();
    final email = account['email']?.toString().trim();
    final phone = account['phone']?.toString().trim();
    final photoUrl = account['photo_url']?.toString();
    final displayName = name?.isNotEmpty == true ? name! : (hi ? 'आपका AIRway खाता' : 'Your AIRway account');

    Widget item(IconData icon, String title, String subtitle, VoidCallback onTap) => Material(
      color: Colors.white,
      child: InkWell(onTap: onTap, child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(children: [
          Container(width: 38, height: 38, alignment: Alignment.center,
            decoration: BoxDecoration(color: const Color(0xFFE7F1EA), borderRadius: BorderRadius.circular(13)),
            child: Icon(icon, color: _Ui.green, size: 20)),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: _Ui.ink)),
            const SizedBox(height: 2),
            Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11.5, color: _Ui.sub)),
          ])),
          const Icon(Icons.chevron_right_rounded, size: 20, color: Color(0xFF89958E)),
        ]),
      )),
    );
    Widget group(List<Widget> children) => Container(
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(17),
        border: Border.all(color: const Color(0xFFE7ECE8)),
        boxShadow: const [BoxShadow(color: Color(0x080E2E1D), blurRadius: 12, offset: Offset(0, 3))]),
      clipBehavior: Clip.antiAlias, child: Column(children: children));
    const sep = Divider(height: 1, thickness: 1, indent: 64, endIndent: 12, color: Color(0xFFEDF1EE));

    return ListView(padding: const EdgeInsets.fromLTRB(18, 12, 18, 24), children: [
      Row(children: [
        Expanded(child: Text(hi ? 'प्रोफ़ाइल' : 'Profile', style: const TextStyle(fontSize: 23, fontWeight: FontWeight.w900, color: _Ui.ink))),
        TextButton(onPressed: _editAccountProfile, style: TextButton.styleFrom(foregroundColor: _Ui.green),
          child: Text(hi ? 'संपादित करें' : 'Edit', style: const TextStyle(fontWeight: FontWeight.w700))),
      ]),
      const SizedBox(height: 8),
      Container(padding: const EdgeInsets.all(15),
        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(18),
          border: Border.all(color: const Color(0xFFE7ECE8)),
          boxShadow: const [BoxShadow(color: Color(0x080E2E1D), blurRadius: 12, offset: Offset(0, 3))]),
        child: Row(children: [
          Stack(clipBehavior: Clip.none, children: [
            CircleAvatar(radius: 37, backgroundColor: const Color(0xFFE7F1EA),
              backgroundImage: photoUrl != null && photoUrl.isNotEmpty ? NetworkImage(photoUrl) : null,
              child: photoUrl == null || photoUrl.isEmpty ? const Icon(Icons.person_rounded, color: _Ui.green, size: 39) : null),
            Positioned(right: -1, bottom: -1, child: Material(color: _Ui.green, shape: const CircleBorder(),
              child: InkWell(customBorder: const CircleBorder(), onTap: _editAccountProfile,
                child: const Padding(padding: EdgeInsets.all(6), child: Icon(Icons.camera_alt_rounded, color: Colors.white, size: 13))))),
          ]),
          const SizedBox(width: 14),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(displayName, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: _Ui.ink)),
            if (email?.isNotEmpty == true) ...[const SizedBox(height: 3), Text(email!, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11.5, color: _Ui.sub))],
            if (phone?.isNotEmpty == true) ...[const SizedBox(height: 2), Text(phone!, style: const TextStyle(fontSize: 11.5, color: _Ui.sub))],
            const SizedBox(height: 6),
            Text(_addresses.length.toString() + (hi ? ' सहेजे गए पते' : ' saved addresses'), style: const TextStyle(fontSize: 11, color: _Ui.sub)),
          ])),
        ])),
      const SizedBox(height: 14),
      Container(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(gradient: const LinearGradient(colors: [Color(0xFFE5F2E9), Color(0xFFF4F9F5)]),
          borderRadius: BorderRadius.circular(16), border: Border.all(color: const Color(0xFFD7E9DC))),
        child: Row(children: [
          const Icon(Icons.spa_rounded, color: Color(0xFF347B50), size: 27), const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(hi ? 'आपके घर की देखभाल, आसान तरीके से' : 'Home care, made simple', style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: Color(0xFF174B30))),
            const SizedBox(height: 4),
            Text(hi ? 'अपनी जानकारी और AIRway अनुभव प्रबंधित करें।' : 'Manage your details and AIRway experience.', style: const TextStyle(fontSize: 11.5, color: _Ui.sub)),
          ])),
          const Icon(Icons.home_work_outlined, color: Color(0xFF6A9B78), size: 42),
        ])),
      const SizedBox(height: 14),
      if (_workerProfile != null) ...[_buildWorkerStatusCard(), const SizedBox(height: 12)],
      if (_workerStatus == null || _workerStatus == 'no_profile') ...[
        group([item(Icons.handyman_outlined, hi ? 'AIRway वर्कर बनें' : 'Become an AIRway Worker',
          hi ? 'अपने क्षेत्र में सेवाएँ देने के लिए आवेदन करें' : 'Apply to provide services in your area', _goToWorkerApplication)]),
        const SizedBox(height: 12),
      ],
      Text(hi ? 'आपका खाता' : 'YOUR ACCOUNT', style: const TextStyle(fontSize: 10.5, letterSpacing: 1.1, fontWeight: FontWeight.w800, color: _Ui.sub)),
      const SizedBox(height: 8),
      group([
        item(Icons.person_outline_rounded, hi ? 'व्यक्तिगत जानकारी' : 'Personal information', hi ? 'नाम, ईमेल, प्रोफ़ाइल फोटो और फ़ोन' : 'Name, email, profile photo and phone', _editAccountProfile), sep,
        item(Icons.location_on_outlined, hi ? 'पते प्रबंधित करें' : 'Manage addresses', address['full_address']?.toString() ?? (hi ? 'सहेजे गए पते' : 'Your saved addresses'), _selectAddress), sep,
        item(Icons.calendar_month_outlined, hi ? 'मेरी बुकिंग' : 'My Bookings', hi ? 'आगामी, चालू और पूरी हुई सेवाएँ' : 'Upcoming, active and completed services', () => _selectTab(2)), sep,
        item(Icons.favorite_border_rounded, hi ? 'पसंदीदा सेवाएँ' : 'Favorite services', hi ? 'बाद के लिए सेव की गई सेवाएँ' : 'Services you saved for later', () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => FavoriteServicesScreen(addressId: int.tryParse(address['id']?.toString() ?? ''))))), sep,
        item(Icons.account_balance_wallet_outlined, hi ? 'वॉलेट' : 'Wallet', hi ? 'बैलेंस और लेन-देन देखें' : 'View balance and transactions', () => _selectTab(3)), sep,
        item(Icons.rate_review_outlined, hi ? 'मेरी रेटिंग' : 'My Ratings', hi ? 'आपकी सेवा प्रतिक्रिया और रेटिंग' : 'Your service feedback and ratings', () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const RatingsScreen()))), sep,
        item(Icons.payments_outlined, hi ? 'भुगतान विकल्प' : 'Payment options', hi ? 'वॉलेट और सुरक्षित ऑनलाइन भुगतान' : 'Wallet and secure online checkout methods', () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PaymentOptionsScreen()))),
      ]),
      const SizedBox(height: 14),
      Text(hi ? 'प्राथमिकताएँ और सहायता' : 'PREFERENCES & SUPPORT', style: const TextStyle(fontSize: 10.5, letterSpacing: 1.1, fontWeight: FontWeight.w800, color: _Ui.sub)),
      const SizedBox(height: 8),
      group([
        item(Icons.notifications_outlined, hi ? 'सूचना प्राथमिकताएँ' : 'Notification preferences', hi ? 'इस डिवाइस पर पुश नोटिफिकेशन नियंत्रित करें' : 'Control push notifications on this device', _openNotificationPreferences), sep,
        item(Icons.card_giftcard_outlined, hi ? 'शेयर करें और कमाएँ' : 'Share & earn', hi ? 'पहली सेवा पूरी होने पर दोस्त को ₹100 और आपको ₹200' : 'Your friend gets ₹100 and you get ₹200 after their first completed service', () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AccountReferralsScreen()))), sep,
        item(Icons.tune_rounded, hi ? 'ऐप प्राथमिकताएँ' : 'App preferences', hi ? 'भाषा सेटिंग' : 'Language settings', () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AccountPreferencesScreen()))), sep,
        item(Icons.security_outlined, hi ? 'पासवर्ड और सुरक्षा' : 'Password & security', hi ? 'अपने खाते का पासवर्ड बदलें या सेट करें' : 'Change or set your account password', () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AccountSecurityScreen()))), sep,
        item(Icons.description_outlined, hi ? 'नियम और गोपनीयता' : 'Terms & Privacy', hi ? 'AIRway के नियम और गोपनीयता जानकारी पढ़ें' : 'Read AIRway terms and privacy information', () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const LegalDocumentsScreen()))), sep,
        item(Icons.person_off_outlined, hi ? 'खाता हटाने का अनुरोध' : 'Delete account', hi ? 'अपना AIRway खाता बंद करने का अनुरोध भेजें' : 'Submit a request to close your account', () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AccountDeletionScreen()))), sep,
        item(Icons.support_agent_outlined, hi ? 'मदद और सहायता' : 'Help & Support', hi ? 'बुकिंग, पते और भुगतान में सहायता' : 'Guidance for bookings, addresses and payments',
          () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => HelpSupportScreen(
            onPrimaryAction: () => _selectTab(2),
            onSecondaryAction: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PaymentOptionsScreen())))))), sep,
        item(Icons.refresh_rounded, hi ? 'खाते की जानकारी रीफ़्रेश करें' : 'Refresh account data', hi ? 'प्रोफ़ाइल और खाते की जानकारी फिर से लोड करें' : 'Reload your profile and account information', _refresh), sep,
        item(Icons.logout_rounded, hi ? 'लॉग आउट' : 'Log out', hi ? 'AIRway से सुरक्षित रूप से साइन आउट करें' : 'Sign out of AIRway securely', _logout),
      ]),
    ]);
  }

  Widget _buildWorkerHomeStatusCard() {
    final status = _workerStatus;
    final isPending = status == 'pending';
    final isApproved = status == 'approved';
    final isRejected = status == 'rejected';

    final color = isPending
        ? const Color(0xFFFFF4DF)
        : isApproved
        ? const Color(0xFFE7F2EC)
        : const Color(0xFFFDECEC);

    final accent = isPending
        ? const Color(0xFFB7791F)
        : isApproved
        ? _Ui.green
        : const Color(0xFFB42318);

    final title = isPending
        ? 'Worker application pending'
        : isApproved
        ? 'You are an approved AIRway worker'
        : 'Worker application needs attention';

    final message = isPending
        ? 'Your application is with our admin team for review. We’ll update this status when a decision is made.'
        : isApproved
        ? 'Your application is approved. Continue to your Worker Dashboard to start managing jobs.'
        : (_workerRejectionReason?.isNotEmpty == true
              ? 'Reason: $_workerRejectionReason'
              : 'Your application was not approved. Open your application to review the next step.');

    return Material(
      color: color,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        // Pending is informational only; never send a submitted application back to the form.
        onTap: isApproved || isPending ? null : _viewWorkerStatus,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                isPending
                    ? Icons.pending_actions_rounded
                    : isApproved
                    ? Icons.verified_rounded
                    : Icons.error_outline_rounded,
                color: accent,
                size: 25,
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: accent,
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      message,
                      style: const TextStyle(
                        color: _Ui.ink,
                        fontSize: 11.5,
                        height: 1.4,
                      ),
                    ),
                    if (isApproved) ...[
                      const SizedBox(height: 12),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: FilledButton.icon(
                          onPressed: _switchToWorkerMode,
                          icon: const Icon(Icons.arrow_forward_rounded, size: 17),
                          label: Text(AirwayText.tr('Continue as Worker', 'वर्कर के रूप में जारी रखें')),
                          style: FilledButton.styleFrom(
                            backgroundColor: _Ui.green,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 10,
                            ),
                            textStyle: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                      ),
                    ],
                    if (isRejected) ...[
                      const SizedBox(height: 7),
                      Text(
                        'View application  ›',
                        style: TextStyle(
                          color: accent,
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildWorkerStatusCard() {
    final status = _workerStatus ?? 'no_profile';
    final isApproved = status == 'approved';
    final isPending = status == 'pending';
    final isRejected = status == 'rejected';

    Color cardColor;
    Color iconColor;
    IconData statusIcon;
    String statusText;

    if (isApproved) {
      cardColor = Colors.green[50]!;
      iconColor = Colors.green;
      statusIcon = Icons.check_circle;
      statusText = 'Approved Worker';
    } else if (isPending) {
      cardColor = Colors.orange[100]!;
      iconColor = Colors.orange;
      statusIcon = Icons.pending_actions;
      statusText = 'Application Pending';
    } else if (isRejected) {
      cardColor = Colors.red[100]!;
      iconColor = Colors.red;
      statusIcon = Icons.cancel;
      statusText = 'Application Rejected';
    } else {
      cardColor = _Ui.pale;
      iconColor = _Ui.green;
      statusIcon = Icons.work_outline;
      statusText = 'Not registered as Worker';
    }

    return Card(
      color: cardColor,
      elevation: 2,
      child: ListTile(
        leading: Icon(statusIcon, color: iconColor, size: 28),
        title: Text(
          isApproved ? 'Switch to Worker Mode' : statusText,
          style: TextStyle(fontWeight: FontWeight.w800, color: iconColor),
        ),
        subtitle: isApproved
            ? Text(AirwayText.tr('You can accept jobs as a verified worker', 'वेरिफ़ाइड वर्कर के रूप में आप जॉब स्वीकार कर सकते हैं'))
            : isPending
            ? Text(AirwayText.tr('Awaiting admin verification', 'एडमिन वेरिफ़िकेशन की प्रतीक्षा है'))
            : isRejected
            ? Text(
                _workerRejectionReason?.isNotEmpty == true
                    ? 'Reason: $_workerRejectionReason'
                    : 'Your application was not approved',
              )
            : Text(AirwayText.tr('Register to earn by providing services', 'सेवाएँ देकर कमाई करने के लिए रजिस्टर करें')),
        trailing: isApproved
            ? Switch(value: true, onChanged: (_) => _switchToWorkerMode())
            : isPending
            ? null
            : isRejected
            ? TextButton(
                onPressed: _viewWorkerStatus,
                child: Text(AirwayText.tr('Reapply', 'फिर से आवेदन करें')),
              )
            : IconButton(
                icon: const Icon(Icons.chevron_right),
                onPressed: _goToWorkerApplication,
              ),
      ),
    );
  }
}

class _PulseBlock extends StatefulWidget {
  const _PulseBlock({required this.height});

  final double height;

  @override
  State<_PulseBlock> createState() => _PulseBlockState();
}

class _PulseBlockState extends State<_PulseBlock>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _animation.stop();
    } else if (!_animation.isAnimating) {
      _animation.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return Container(
        height: widget.height,
        decoration: BoxDecoration(color: _Ui.pale, borderRadius: BorderRadius.circular(20)),
      );
    }
    return AnimatedBuilder(
      animation: _animation,
      builder: (context, _) => Container(
        height: widget.height,
        decoration: BoxDecoration(
          color: Color.lerp(
            const Color(0xFFE4ECE5),
            const Color(0xFFF6F9F4),
            _animation.value,
          ),
          borderRadius: BorderRadius.circular(21),
        ),
      ),
    );
  }
}


/// Compact AIRway brand built only from the supplied original logo artwork.
class _AnimatedAirwayBrand extends StatefulWidget {
  const _AnimatedAirwayBrand();

  @override
  State<_AnimatedAirwayBrand> createState() => _AnimatedAirwayBrandState();
}

class _AnimatedAirwayBrandState extends State<_AnimatedAirwayBrand>
    with SingleTickerProviderStateMixin {
  static const _growthDuration = Duration(milliseconds: 3600);

  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1350),
  );

  @override
  void initState() {
    super.initState();
    _controller.forward();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) _controller.value = 1;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  double _leafProgress(double startMs) {
    final totalMs = _growthDuration.inMilliseconds.toDouble();
    final start = (startMs / totalMs).clamp(0.0, 1.0).toDouble();
    final end = ((startMs + 520) / totalMs).clamp(0.0, 1.0).toDouble();
    if (_controller.value <= start) return 0;
    return Curves.easeOutBack.transform(
      Interval(start, end > start ? end : 1).transform(_controller.value),
    ).clamp(0.0, 1.0).toDouble();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      height: 80,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final vineProgress = Curves.easeInOutCubic.transform(
            Interval(0.08, 0.94).transform(_controller.value),
          );
          return Stack(
            fit: StackFit.expand,
            clipBehavior: Clip.hardEdge,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: SizedBox(
                  width: 48,
                  height: 54,
                  child: CustomPaint(
                    painter: _AirwaySymbolPainter(
                      innerLeafProgress: _leafProgress(260),
                    ),
                  ),
                ),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Text(
                    'AIRway',
                    textScaler: TextScaler.noScaling,
                    maxLines: 1,
                    style: const TextStyle(
                      fontFamily: 'Georgia',
                      fontSize: 32,
                      fontWeight: FontWeight.w500,
                      letterSpacing: 0.5,
                      height: 1,
                      color: Color(0xFF1A1917),
                    ),
                  ),
                ),
              ),
              Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(
                    painter: _AirwayVinePainter(
                      vineProgress: vineProgress,
                      leaf1Progress: _leafProgress(760),
                      leaf2Progress: _leafProgress(1180),
                      leaf3Progress: _leafProgress(1630),
                      leaf4Progress: _leafProgress(2070),
                      leaf5Progress: _leafProgress(2500),
                      leaf6Progress: _leafProgress(2920),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _AirwaySymbolPainter extends CustomPainter {
  const _AirwaySymbolPainter({required this.innerLeafProgress});

  final double innerLeafProgress;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 100, size.height / 110);

    final ink = Paint()
      ..color = const Color(0xFF1A1917)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeJoin = StrokeJoin.round;
    final brown = Paint()..color = const Color(0xFFA88468);
    final green = Paint()
      ..color = const Color(0xFF6F8669)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 7;
    final fineInk = Paint()
      ..color = const Color(0xFF1A1917)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeJoin = StrokeJoin.round;

    final roof = Path()
      ..moveTo(10, 35)
      ..lineTo(50, 10)
      ..lineTo(90, 35)
      ..lineTo(85, 42)
      ..lineTo(50, 20)
      ..lineTo(15, 42)
      ..close();
    canvas.drawPath(roof, brown);
    canvas.drawPath(roof, ink);

    for (final rect in <Rect>[
      const Rect.fromLTWH(16, 38, 12, 54),
      const Rect.fromLTWH(72, 38, 12, 54),
    ]) {
      canvas.drawRect(rect, brown);
      canvas.drawRect(rect, ink);
    }

    final outerArch = Path()
      ..moveTo(28, 92)
      ..lineTo(28, 52)
      ..cubicTo(28, 27.7, 72, 27.7, 72, 52)
      ..lineTo(72, 92);
    canvas.drawPath(outerArch, green);
    canvas.drawPath(outerArch, fineInk);

    final innerArch = Path()
      ..moveTo(35, 92)
      ..lineTo(35, 53)
      ..cubicTo(35, 36.4, 65, 36.4, 65, 53)
      ..lineTo(65, 92);
    canvas.drawPath(innerArch, fineInk);

    final sill = Rect.fromLTWH(16, 92, 68, 10);
    canvas.drawRect(sill, brown);
    canvas.drawRect(sill, ink);

    final stem = Path()
      ..moveTo(40, 92)
      ..quadraticBezierTo(40, 72, 54, 66);
    canvas.drawPath(
      stem,
      Paint()
        ..color = const Color(0xFF1A1917)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.5
        ..strokeCap = StrokeCap.round,
    );

    canvas.save();
    canvas.translate(51, 69);
    canvas.scale(0.2 + (0.8 * innerLeafProgress));
    final leaf = Path()
      ..moveTo(-7, 7)
      ..cubicTo(-7, -5, 7, -7, 7, -7)
      ..cubicTo(7, -7, 7, 7, -7, 7)
      ..close();
    canvas.drawPath(leaf, Paint()..color = const Color(0xFF7C9674));
    canvas.drawPath(
      leaf,
      Paint()
        ..color = const Color(0xFF1A1917)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3,
    );
    canvas.restore();
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _AirwaySymbolPainter oldDelegate) =>
      oldDelegate.innerLeafProgress != innerLeafProgress;
}

class _AirwayVinePainter extends CustomPainter {
  const _AirwayVinePainter({
    required this.vineProgress,
    required this.leaf1Progress,
    required this.leaf2Progress,
    required this.leaf3Progress,
    required this.leaf4Progress,
    required this.leaf5Progress,
    required this.leaf6Progress,
  });

  final double vineProgress;
  final double leaf1Progress;
  final double leaf2Progress;
  final double leaf3Progress;
  final double leaf4Progress;
  final double leaf5Progress;
  final double leaf6Progress;

  static const _stem = Color(0xFF496B43);
  static const _stemLight = Color(0xFF78966A);
  static const _leafDark = Color(0xFF477348);
  static const _leafLight = Color(0xFFA8C58B);
  static const _outline = Color(0xFF426443);

  void _drawGrowingPath(Canvas canvas, Path path, double progress) {
    if (progress <= 0) return;
    final metrics = path.computeMetrics();
    for (final metric in metrics) {
      final visible = metric.extractPath(
        0,
        metric.length * progress.clamp(0.0, 1.0).toDouble(),
      );
      canvas.drawPath(
        visible,
        Paint()
          ..color = _stem.withAlpha(45)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 5.2
          ..strokeCap = StrokeCap.round
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2),
      );
      canvas.drawPath(
        visible,
        Paint()
          ..color = _stem
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.7
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
      canvas.drawPath(
        visible,
        Paint()
          ..color = _stemLight.withAlpha(175)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.85
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  Path _leafShape() => Path()
    ..moveTo(0, 0)
    ..cubicTo(4, -10, 15, -15, 24, -9)
    ..cubicTo(27, 0, 17, 10, 0, 0)
    ..close();

  void _drawLeaf(
    Canvas canvas,
    Offset origin,
    double progress,
    double rotation,
    double scale,
  ) {
    if (progress <= 0) return;

    canvas.save();
    canvas.translate(origin.dx, origin.dy);
    canvas.rotate(rotation);
    final pop = Curves.easeOutBack.transform(progress).clamp(0.0, 1.08).toDouble();
    canvas.scale(scale * pop);

    final leaf = _leafShape();
    final bounds = leaf.getBounds();

    canvas.drawPath(
      leaf,
      Paint()
        ..color = const Color(0xFF244A2D).withAlpha(35)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.2),
    );
    canvas.drawPath(
      leaf,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.bottomLeft,
          end: Alignment.topRight,
          colors: [_leafDark, Color(0xFF6F9A5D), _leafLight],
          stops: [0, 0.58, 1],
        ).createShader(bounds),
    );
    canvas.drawPath(
      leaf,
      Paint()
        ..color = _outline.withAlpha(180)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.75,
    );

    // A fine midrib and two delicate side veins make the leaves feel botanical.
    final veins = Path()
      ..moveTo(1.5, -0.2)
      ..quadraticBezierTo(11, -4.5, 23, -8.5)
      ..moveTo(8, -3)
      ..quadraticBezierTo(9, -7, 7, -9)
      ..moveTo(14, -5)
      ..quadraticBezierTo(17, -8, 18, -10);
    canvas.drawPath(
      veins,
      Paint()
        ..color = const Color(0xFFD8E7C4).withAlpha(185)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.65
        ..strokeCap = StrokeCap.round,
    );
    canvas.restore();
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 310, size.height / 80);

    // The main stem grows out from the little plant inside the house arch,
    // then travels in a relaxed, organic arc above the AIRway wordmark.
    final mainStem = Path()
      ..moveTo(31, 55)
      ..cubicTo(49, 54, 61, 43, 79, 40)
      ..cubicTo(103, 35, 119, 48, 143, 39)
      ..cubicTo(166, 30, 178, 17, 204, 20)
      ..cubicTo(226, 22, 237, 31, 254, 23)
      ..cubicTo(270, 15, 282, 13, 292, 22)
      ..cubicTo(301, 31, 295, 40, 286, 37)
      ..cubicTo(281, 35, 281, 31, 285, 29);

    _drawGrowingPath(canvas, mainStem, vineProgress);

    // Fine side shoots branch naturally from the main vine.
    final shoots = <Path>[
      Path()
        ..moveTo(76, 41)
        ..cubicTo(78, 33, 83, 27, 92, 23),
      Path()
        ..moveTo(139, 40)
        ..cubicTo(143, 31, 149, 25, 159, 22),
      Path()
        ..moveTo(199, 20)
        ..cubicTo(202, 13, 207, 9, 215, 7),
      Path()
        ..moveTo(251, 24)
        ..cubicTo(255, 17, 261, 13, 269, 12),
    ];
    for (var i = 0; i < shoots.length; i++) {
      final threshold = 0.22 + (i * 0.16);
      final shootProgress =
          ((vineProgress - threshold) / (1 - threshold)).clamp(0.0, 1.0).toDouble();
      _drawGrowingPath(canvas, shoots[i], Curves.easeOut.transform(shootProgress));
    }

    _drawLeaf(canvas, const Offset(61, 45), leaf1Progress, -0.78, 0.72);
    _drawLeaf(canvas, const Offset(91, 24), leaf2Progress, -0.95, 0.68);
    _drawLeaf(canvas, const Offset(151, 29), leaf3Progress, -0.82, 0.72);
    _drawLeaf(canvas, const Offset(211, 13), leaf4Progress, -0.9, 0.66);
    _drawLeaf(canvas, const Offset(263, 18), leaf5Progress, -0.8, 0.7);
    _drawLeaf(canvas, const Offset(287, 36), leaf6Progress, 2.35, 0.58);

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _AirwayVinePainter oldDelegate) =>
      oldDelegate.vineProgress != vineProgress ||
      oldDelegate.leaf1Progress != leaf1Progress ||
      oldDelegate.leaf2Progress != leaf2Progress ||
      oldDelegate.leaf3Progress != leaf3Progress ||
      oldDelegate.leaf4Progress != leaf4Progress ||
      oldDelegate.leaf5Progress != leaf5Progress ||
      oldDelegate.leaf6Progress != leaf6Progress;
}

/// Fetch the address-specific catalogue once per search, then filter as the
/// user types. Prices and availability still come from the service detail API.
class _ServiceMatches extends StatefulWidget {
  const _ServiceMatches({
    super.key, required this.addressId, required this.query,
    required this.hasCategories, required this.onPick,
  });
  final int? addressId;
  final String query;
  final bool hasCategories;
  final ValueChanged<Service> onPick;

  @override
  State<_ServiceMatches> createState() => _ServiceMatchesState();
}

class _ServiceMatchesState extends State<_ServiceMatches> {
  late Future<List<Service>> _services = CatalogApi.listServices(addressId: widget.addressId);

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: FutureBuilder<List<Service>>(
        future: _services,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return LinearProgressIndicator(semanticsLabel: t('Searching services', 'सेवाएँ खोज रहे हैं'));
          }
          if (snapshot.hasError) {
            return ListTile(
              title: Text(t('Could not load services.', 'सेवाएँ नहीं मिल पाईं।')),
              trailing: TextButton(
                onPressed: () => setState(() {
                  _services = CatalogApi.listServices(addressId: widget.addressId);
                }),
                child: Text(t('Retry', 'फिर कोशिश करें')),
              ),
            );
          }
          final words = widget.query.split(RegExp(r'\s+'));
          final matches = (snapshot.data ?? const <Service>[]).where((service) {
            if (!service.isAvailable) return false;
            final text = [service.title, service.titleHi ?? '', service.categoryName,
                service.categoryRootName].join(' ').toLowerCase();
            return words.every((word) => text.contains(word));
          }).toList();
          if (matches.isEmpty) {
            return widget.hasCategories ? const SizedBox.shrink() : Padding(
              padding: const EdgeInsets.symmetric(vertical: 22),
              child: Text(t('No matching services. Try a shorter name or browse all services.',
                  'सेवा नहीं मिली। छोटा नाम लिखें या सभी सेवाएँ देखें।'),
                  style: const TextStyle(color: LocationLook.muted)),
            );
          }
          matches.sort((a, b) {
            final aFirst = a.displayTitle.toLowerCase().startsWith(widget.query);
            final bFirst = b.displayTitle.toLowerCase().startsWith(widget.query);
            if (aFirst != bFirst) return aFirst ? -1 : 1;
            return a.displayTitle.compareTo(b.displayTitle);
          });
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(t('Services (${matches.length})', 'सेवाएँ (${matches.length})'), style: LocationLook.title),
            const SizedBox(height: 8),
            for (final service in matches)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: SizedBox.square(
                    dimension: 48,
                    child: _HomeImage(url: _serviceImage(service), title: service.categoryRootName),
                  ),
                ),
                title: Text(service.displayTitle, style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text([service.categoryName, _servicePrice(service)]
                    .where((text) => text.isNotEmpty).join(' · ')),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => widget.onPick(service),
              ),
          ]);
        },
      ),
    );
  }
}
