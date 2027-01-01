import 'package:airway/core/widgets/airway_motion.dart';
import 'package:airway/features/catalog/data/service_search.dart';
import 'package:airway/features/booking/presentation/booking_tracking_screen.dart';
import 'package:airway/core/widgets/customer_ui.dart';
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

part 'customer_profile.dart';
part 'home_discovery.dart';
part 'home_appointment.dart';

// AIRway customer home. The selected address determines the catalogue and prices.
class _Ui {
  static const green = AirwayColors.primary;
  static const ink = AirwayColors.text;
  static const sub = Color(0xFF5F6A64);
  static const bg = AirwayColors.background;
  static const pale = Color(0xFFEAF1EA);
  static const soft = Color(0xFFF6F8F7);
  static const line = Color(0xFFE3E9E5);
  static const section = TextStyle(
    color: ink, fontSize: 17, fontWeight: FontWeight.w700, letterSpacing: -.25,
  );
  static const small = TextStyle(color: sub, fontSize: 13, height: 1.35);
}

class CustomerHomeScreen extends StatefulWidget {
  const CustomerHomeScreen({super.key});
  @override
  State<CustomerHomeScreen> createState() => _CustomerHomeScreenState();
}

class _CustomerHomeScreenState extends State<CustomerHomeScreen> with WidgetsBindingObserver {
  StreamSubscription<RemoteMessage>? _pushOpenSubscription;
  StreamSubscription<RemoteMessage>? _visitMessages;
  Timer? _serviceOtpRefreshTimer;
  int _visitGeneration = 0;
  int? _preferredVisit;
  bool _reloadRecent = true;
  bool _resumed = true;
  final _appointmentsOnHome = ValueNotifier<List<Map<String, dynamic>>>(const []);
  bool _showingAppointments = false;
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
  final _recentViews = <catalog.ServiceVisit>[];
  late final StreamSubscription<catalog.ServiceVisit> _visitSubscription;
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

  bool _switchingRole = false;
  bool _profileUnavailable = false;
  int _profileVersion = 0;
  WorkerApplicationInfo _application = const WorkerApplicationInfo();
  String? get _workerStatus => _application.status;
  String? get _workerRejectionReason => _application.reason;

  @override
  void initState() {
    super.initState();
    PushNotificationService.initializeForAuthenticatedUser().catchError((_) {});
    _visitSubscription = catalog.ServiceDetailScreen.visits.listen(_rememberVisit);
    _pushOpenSubscription = FirebaseMessaging.onMessageOpenedApp.listen(_handlePushOpen);
    FirebaseMessaging.instance.getInitialMessage().then((message) {
      if (message != null) _handlePushOpen(message);
    });
    _refresh();
    WidgetsBinding.instance.addObserver(this);
    _visitMessages = FirebaseMessaging.onMessage.listen((message) {
      if (mounted && _visitEvent(message)) unawaited(_loadHomeOrders());
    });
    _scheduleVisits();
  }

  bool _visitEvent(RemoteMessage message) => const {
    'customer_completion_otp', 'customer_worker_arrived',
    'customer_visit_started', 'customer_visit_completed',
    'booking_availability', 'booking_expired',
  }.contains(message.data['notification_kind']);

  void _scheduleVisits() {
    _serviceOtpRefreshTimer?.cancel();
    if (!mounted || !_resumed) return;
    final seconds = _appointmentsOnHome.value.isEmpty ? 30 : 5;
    _serviceOtpRefreshTimer = Timer(Duration(seconds: seconds), () async {
      if (!mounted) return;
      if (_tab == 0 && !_searching && _addressId != null &&
          (_showingAppointments || ModalRoute.of(context)?.isCurrent == true)) {
        await _loadHomeOrders();
      }
      _scheduleVisits();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _resumed = state == AppLifecycleState.resumed;
    if (!_resumed) {
      _visitGeneration++;
      _appointmentsOnHome.value = const [];
      _serviceOtpRefreshTimer?.cancel();
    } else {
      unawaited(_loadHomeOrders());
      _scheduleVisits();
    }
  }

  void _handlePushOpen(RemoteMessage message) {
    if (!mounted || !_visitEvent(message)) return;
    final orderId = int.tryParse('${message.data['order_id']}');
    if (orderId != null && const {'booking_availability', 'booking_expired'}
        .contains(message.data['notification_kind'])) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _switchingRole) return;
        Navigator.of(context).push<void>(MaterialPageRoute(
          builder: (_) => CustomerOrderScreen(orderId: orderId),
        )).then((_) {
          if (mounted) unawaited(_loadHomeOrders());
        });
      });
      WidgetsBinding.instance.ensureVisualUpdate();
      return;
    }
    _preferredVisit = int.tryParse('${message.data['booking_id']}');
    _selectTab(0);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _visitMessages?.cancel();
    _pushOpenSubscription?.cancel();
    _serviceOtpRefreshTimer?.cancel();
    _appointmentsOnHome.dispose();
    _search.dispose();
    _searchFocus.dispose();
    _homeScroll.dispose();
    _visitSubscription.cancel();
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
      _catalogError = null;
      _catalogCategories = [];
      _popularCatalogServices = [];
      _homeBanners = [];
    });
    unawaited(_loadCustomerName());
    try {
      final list = await LocationApi.addresses();
      if (!mounted || version != _refreshVersion) return;
      final previous = (_addressId, _active?['latitude'], _active?['longitude']);
      setState(() {
        _addresses = list;
        if (previous != (_addressId, _active?['latitude'], _active?['longitude'])) {
          _recentViews.clear();
        }
      });
      final id = _addressId;
      if (id == null) return;
      unawaited(_loadHomeOrders());
      unawaited(_loadFavorites());
      if (_active?['is_serviceable'] != false) await _loadCatalog(id, version);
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

  void _rememberVisit(catalog.ServiceVisit visit) {
    if (!mounted || visit.addressId != _addressId) return;
    setState(() {
      _recentViews.removeWhere((item) => item.service.id == visit.service.id);
      _recentViews.insert(0, visit);
      if (_recentViews.length > 6) _recentViews.removeLast();
    });
  }

  Future<void> _openServiceId(int id, {Map<String, dynamic>? previousAnswers}) async {
    final version = _refreshVersion;
    final addressId = _addressId;
    if (_openingService != null || addressId == null) return;
    setState(() => _openingService = id);
    try {
      final service = await CatalogApi.getService(
        id,
        addressId: addressId,
        audience: previousAnswers?['beauty_audience']?.toString(),
        categoryAnswers: previousAnswers,
      );
      if (!mounted || _tab != 0 || _searching || version != _refreshVersion ||
          ModalRoute.of(context)?.isCurrent != true) return;
      if (!service.isAvailable) {
        setState(() => _recentViews.removeWhere((item) => item.service.id == id));
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
          AirwayText.tr('Unavailable at this address.', 'इस पते पर उपलब्ध नहीं है।'),
        )));
        return;
      }
      if (previousAnswers == null) {
        await _openCatalogService(service, addressId);
      } else {
        // Reload price and availability, but keep the user's category choices.
        await _showServiceDetails(service.id, addressId, previousAnswers, loaded: service);
      }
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
    if (!mounted || !_resumed) return;
    if (_readingOrders) {
      _repeatOrderRefresh = true;
      return;
    }
    _readingOrders = true;
    final generation = _visitGeneration;
    try {
      final data = await BookingApi.request(
        '/api/v1/bookings/home-visits/?recent=${_reloadRecent ? 1 : 0}',
      );
      if (!mounted || generation != _visitGeneration) return;
      if (data['recent'] is List) {
        _reloadRecent = false;
        setState(() => _pastServices = [
          for (final row in (data['recent'] as List).whereType<Map>())
            if (row['service_id'] is int)
              (id: row['service_id'] as int, title: row['service__title'].toString()),
        ]);
      }
      final cards = [
        for (final item in (data['visits'] as List).whereType<Map>())
          Map<String, dynamic>.from(item),
      ];
      final seen = <int>{};
      for (final card in cards) {
        final finish = card['completion_otp'];
        final start = card['service_start_otp'];
        if (finish is Map && card['status'] == 'in_progress') {
          card['completion'] = true;
          card['code'] = finish['code'];
          card['expires_at'] = finish['expires_at'];
        } else if (start is Map) {
          final group = card['appointment_group_id'] as int?;
          if (group != null && !seen.add(group)) continue;
          card['can_refresh'] = true;
          card['code'] = start['code'];
          card['expires_at'] = start['expires_at'];
          // Issue once for the whole appointment. Renewals are customer-initiated.
          if (start['available'] == false && mounted && _resumed) {
            try {
              final issued = await BookingApi.request(
                '/api/v1/bookings/${card['booking_id']}/service-start-otp/',
                method: 'POST', data: const {},
              );
              card['code'] = issued['code'];
              card['expires_at'] = issued['expires_at'];
            } catch (_) {
              // A second device may have just issued it. Reconcile on refresh.
            }
          }
        }
      }
      if (!mounted || generation != _visitGeneration) return;
      int priority(Map row) => row['code'] != null ? 0 :
          row['can_refresh'] == true ? 1 : row['status'] == 'in_progress' ? 2 : 3;
      cards.sort((a, b) {
        final byStatus = priority(a).compareTo(priority(b));
        if (byStatus != 0) return byStatus;
        if (a['booking_id'] != b['booking_id']) {
          if (a['booking_id'] == _preferredVisit) return -1;
          if (b['booking_id'] == _preferredVisit) return 1;
        }
        final byTime = '${a['scheduled_at']}'.compareTo('${b['scheduled_at']}');
        return byTime != 0 ? byTime : (a['booking_id'] as int).compareTo(b['booking_id'] as int);
      });
      if (_appointmentsOnHome.value.length > cards.length && data['recent'] == null) {
        _reloadRecent = true;
      }
      if (_preferredVisit != null && !cards.any((card) => card['booking_id'] == _preferredVisit)) {
        _preferredVisit = null;
      }
      _appointmentsOnHome.value = cards;
      _scheduleVisits();
    } catch (_) {
      // Never keep displaying an unconfirmed code while offline.
      if (mounted && generation == _visitGeneration) {
        _appointmentsOnHome.value = [
          for (final row in _appointmentsOnHome.value)
            {...row, 'code': null, 'offline': true},
        ];
      }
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
                if (!vehicleContext.mounted) return;
                final categoriesToShow = filteredVehicleCategory.children;
                if (categoriesToShow.isEmpty) {
                  ScaffoldMessenger.of(vehicleContext).showSnackBar(
                    SnackBar(content: Text(AirwayText.tr('No service categories are configured for $vehicleSlug yet.', '$vehicleSlug के लिए सेवा श्रेणियाँ अभी उपलब्ध नहीं हैं।'))),
                  );
                  return;
                }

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
    if (mounted) await _showServiceDetails(service.id, addressId, answers);
  }

  Future<void> _showServiceDetails(
    int serviceId,
    int? addressId,
    Map<String, dynamic> answers, {
    Service? loaded,
  }) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => catalog.ServiceDetailScreen(
          serviceId: serviceId,
          initialService: loaded,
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
    _reloadRecent = true;
    unawaited(_loadHomeOrders());
  }

  Future<void> _loadCustomerName() async {
    final version = ++_profileVersion;
    try {
      final response = await LocationApi.request('/api/v1/auth/me/');
      if (!mounted || version != _profileVersion) return;
      if (response is! Map) throw const FormatException('Invalid profile');
      final data = response['user'] is Map
          ? Map<String, dynamic>.from(response['user'] as Map)
          : Map<String, dynamic>.from(response);
      final application = await WorkerApplicationInfo.read(response);
      if (!mounted || version != _profileVersion) return;
      final name = [data['full_name'], data['name'], data['first_name'], data['username']]
          .map((v) => v?.toString().trim() ?? '').where((v) => v.isNotEmpty).firstOrNull;
      setState(() {
        _accountData = data;
        _application = application;
        _profileUnavailable = false;
        if (name != null) _customerName = name.split(RegExp(r'\s+')).first;
      });
    } catch (_) {
      if (mounted && version == _profileVersion) setState(() => _profileUnavailable = true);
    }
  }

  Future<void> _editAccountProfile() async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const AccountProfileScreen()),
    );
    if (changed != true || !mounted) return;
    await _loadCustomerName();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
      AirwayText.tr('Profile saved', 'प्रोफ़ाइल सेव हो गई'),
    )));
  }

  Future<void> _openNotificationPreferences() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => const NotificationPreferencesScreen()),
    );
  }

  Future<void> _switchToWorkerMode() async {
    if (!mounted || _switchingRole) return;
    setState(() => _switchingRole = true);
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
      setState(() => _switchingRole = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(AirwayText.tr('Failed to switch mode: $e', 'मोड बदलना विफल: $e'))));
    }
  }

  Future<void> _goToWorkerApplication() async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const WorkerApplicationScreen()),
    );
    if (mounted) await _loadCustomerName();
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
    _recentViews.clear();
    CustomerCartState.clear();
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
    if (returning) {
      _appointmentsOnHome.value = const [];
      _syncHomeAfterNavigation();
    }
    if (index == 0 && !returning) unawaited(_loadHomeOrders());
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
        bottomNavigationBar: !ready || _searching ? null : Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_tab == 0 || _tab == 1) CustomerMiniCart(onTap: _openCart),
            NavigationBarTheme(
              data: NavigationBarTheme.of(context).copyWith(
                labelTextStyle: WidgetStateProperty.resolveWith<TextStyle>((states) {
                  final selected = states.contains(WidgetState.selected);
                  return TextStyle(
                    fontSize: narrow ? 11 : 12, fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected ? _Ui.green : _Ui.sub,
                  );
                }),
                iconTheme: WidgetStateProperty.resolveWith<IconThemeData>((states) =>
                    IconThemeData(
                      size: 21,
                      color: states.contains(WidgetState.selected) ? _Ui.green : _Ui.sub,
                    )),
              ),
              child: NavigationBar(
              animationDuration: AirMotion.time(context, 235),
                height: 68,
                elevation: 0,
                backgroundColor: Colors.white,
                surfaceTintColor: Colors.transparent,
                indicatorColor: _Ui.pale,
                selectedIndex: _tab,
                labelBehavior: narrow ? NavigationDestinationLabelBehavior.onlyShowSelected
                    : NavigationDestinationLabelBehavior.alwaysShow,
                onDestinationSelected: (index) {
                if (index != _tab) AirMotion.selection(context);
                _selectTab(index);
              },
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
                    child: TickerMode(
                      enabled: _tab == 0,
                      child: LayoutBuilder(builder: (_, box) => Column(children: [
                        Expanded(child: _home(active)),
                        if (!_searching) ConstrainedBox(
                          constraints: BoxConstraints(maxHeight: box.maxHeight * .50),
                          child: SingleChildScrollView(primary: false, child: _bookingPopup(pinned: true)),
                        ),
                      ])),
                    ),
                  ),
                  if (_tab == 1) ServiceCategoriesScreen(
                    title: t('Services', 'सेवाएँ'),
                    initialCategories: _catalogCategories.isEmpty ? null : _catalogCategories,
                    addressId: _addressId,
                    embedded: true,
                  ),
                  if (_tab == 2) _bookings(),
                  if (_tab == 3) const WalletScreen(),
                  if (_tab == 4) this._profile(active),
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
    padding: const EdgeInsets.all(16),
    children: [
      const Row(children: [
        Expanded(flex: 2, child: _PulseBlock(height: 42)),
        Spacer(),
        Expanded(child: _PulseBlock(height: 42)),
      ]),
      for (final h in [24.0, 46.0, 150.0, 20.0]) ...[
        const SizedBox(height: 13),
        _PulseBlock(height: h),
      ],
      for (var row = 0; row < 2; row++) ...[
        const SizedBox(height: 13),
        Row(children: [
          for (var column = 0; column < 4; column++) ...[
            if (column != 0) const SizedBox(width: 12),
            const Expanded(child: _PulseBlock(height: 66)),
          ],
        ]),
      ],
    ],
  );

  Future<void> _refreshServiceStartOtp(int bookingId) async {
    await BookingApi.request(
      '/api/v1/bookings/$bookingId/service-start-otp/',
      method: 'POST',
      data: const {},
    );
    await _loadHomeOrders();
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
            padding: const EdgeInsets.only(bottom: 18),
            children: [
              _homeHeader(address, suggestions),
              if (!_searching) _bookingPopup(pinned: false),
              if (address['is_serviceable'] == false) ...[
                if (hasWorkerStatus)
                  Padding(padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: _buildWorkerHomeStatusCard()),
                Container(
                  margin: const EdgeInsets.all(16), padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(color: _Ui.soft, borderRadius: BorderRadius.circular(20)),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Icon(Icons.location_off_outlined, color: _Ui.green, size: 28),
                    const SizedBox(height: 12),
                    Text(t('We don’t serve this address yet', 'इस पते पर अभी सेवा उपलब्ध नहीं है'),
                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: _Ui.ink)),
                    const SizedBox(height: 6),
                    Text(t('Check the map pin or choose another address to see available services.',
                        'मैप पिन जाँचें या उपलब्ध सेवाएँ देखने के लिए दूसरा पता चुनें।'),
                        style: _Ui.small),
                    const SizedBox(height: 14),
                    FilledButton.icon(onPressed: _selectAddress, icon: const Icon(Icons.place_outlined),
                        label: Text(t('Change address', 'पता बदलें'))),
                  ]),
                ),
              ] else if (_searching) ...[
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
                    query: query, hasCategories: related.isNotEmpty, onBrowse: _openAllServices,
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
                _sectionTitle(t('Explore services', 'सेवाएँ देखें'),
                    action: t('View all', 'सभी देखें'), onTap: _openAllServices),
                if (_catalogCategories.isNotEmpty)
                  _categoryGrid(_catalogCategories.take(8).toList(), addressId)
                else
                  ListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                    titleTextStyle: _Ui.small,
                    leading: Icon(_catalogError != null ? Icons.cloud_off_outlined : Icons.place_outlined),
                    title: Text(_catalogError ?? t('No services at this address yet.',
                        'इस पते पर अभी सेवाएँ उपलब्ध नहीं हैं।')),
                    trailing: TextButton(
                      onPressed: _catalogError != null ? _refresh : _selectAddress,
                      child: Text(_catalogError != null ? t('Retry', 'फिर कोशिश करें') : t('Change', 'बदलें')),
                    ),
                  ),
                if (hasWorkerStatus)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                    child: _buildWorkerHomeStatusCard(),
                  ),
                if (_homeBanners.isNotEmpty || _catalogCategories.isNotEmpty)
                  _offerCarousel(),
                if (_pastServices.isNotEmpty) ...[
                  _sectionTitle(t('Book again', 'फिर से बुक करें')),
                  _repeatStrip(),
                ],
                if (_popularCatalogServices.isNotEmpty) ...[
                  _sectionTitle(t('Popular near you', 'आपके पास लोकप्रिय'),
                      action: t('View all', 'सभी देखें'), onTap: _openAllServices),
                  _popularStrip(addressId),
                ],
                if (_recentViews.isNotEmpty) ...[
                  _sectionTitle(
                    t('Recently viewed', 'हाल ही में देखी गई सेवाएँ'),
                    action: t('Clear', 'हटाएँ'),
                    onTap: () => setState(_recentViews.clear),
                  ),
                  _recentStrip(List.of(_recentViews)),
                ],
                _sectionTitle(t('Quick access', 'ज़रूरी विकल्प')),
                _homeShortcuts(),
                _referralCard(),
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
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: _selectAddress,
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      const Icon(Icons.location_on_outlined, size: 18, color: _Ui.green),
                      const SizedBox(width: 5),
                      Flexible(child: Text(
                        addressLabel(address['label']),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w700, color: _Ui.ink,
                        ),
                      )),
                      const SizedBox(width: 3),
                      const Icon(Icons.keyboard_arrow_down_rounded, size: 18, color: _Ui.ink),
                    ]),
                    const SizedBox(height: 2),
                    Text(
                      summary.isEmpty ? t('Select address', 'पता चुनें') : summary,
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: _Ui.sub, fontSize: 12, height: 1.3,
                      ),
                    ),
                  ]),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          NotificationBellButton(color: _Ui.ink, onVisit: (id) {
            _preferredVisit = id;
            _selectTab(0);
          }),
          CustomerCartBadge(color: _Ui.ink, onTap: _openCart),
        ]),
        const SizedBox(height: 10),
        if (!_searching) ...[
          Text(
            t('$greeting$name!', 'नमस्ते$name!'),
            maxLines: 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: _Ui.ink, fontSize: 19, fontWeight: FontWeight.w700,
              letterSpacing: -.4, height: 1.25,
            ),
          ),
          const SizedBox(height: 10),
        ],
        if (address['is_serviceable'] != false)
          AnimatedContainer(
          duration: LocationLook.motion(context),
          decoration: BoxDecoration(
            color: _searching ? Colors.white : _Ui.soft,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: _searching ? _Ui.green : _Ui.line),
          ),
          child: Row(children: [
            if (_searching)
              IconButton(
                tooltip: t('Close search', 'खोज बंद करें'),
                onPressed: () => _selectTab(0),
                icon: const Icon(Icons.arrow_back_rounded, color: LocationLook.forest),
              )
            else
              const Padding(padding: EdgeInsets.only(left: 12, right: 8),
                child: Icon(Icons.search_rounded, size: 21, color: LocationLook.forest)),
            Expanded(key: const ValueKey('search-field'), child: Stack(alignment: Alignment.centerLeft, children: [
              if (!_searching && _query.isEmpty)
                IgnorePointer(child: _SearchHint(examples: suggestions)),
              Semantics(
                label: t('Search services', 'सेवाएँ खोजें'),
                child: TextField(
                  key: const ValueKey('home-service-search'),
                  controller: _search, focusNode: _searchFocus,
                  style: const TextStyle(fontSize: 14, color: _Ui.ink),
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
                    isCollapsed: true, filled: false, hintStyle: _Ui.small,
                    contentPadding: const EdgeInsets.symmetric(vertical: 12),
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
                icon: const Icon(Icons.grid_view_rounded, size: 19, color: _Ui.green),
              )
            else
              const SizedBox(width: 12),
          ]),
        ),
      ]),
    );
  }

  Widget _terms(List<String> terms, IconData icon) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Wrap(spacing: 8, runSpacing: 6, children: [
      for (final term in terms)
        ActionChip(
          onPressed: () => _searchFor(term),
          avatar: Icon(icon, size: 17, color: _Ui.green),
          label: Text(term, maxLines: 1, overflow: TextOverflow.ellipsis),
          labelStyle: const TextStyle(fontSize: 12, color: _Ui.ink),
          backgroundColor: _Ui.soft,
          side: const BorderSide(color: LocationLook.outline),
        ),
    ]),
  );

  Widget _sectionTitle(String title, {String? action, VoidCallback? onTap}) => Padding(
    padding: action == null
        ? const EdgeInsets.fromLTRB(16, 18, 16, 10)
        : const EdgeInsets.fromLTRB(16, 4, 8, 0),
    child: Row(children: [
      Expanded(child: Text(title, style: _Ui.section)),
      if (action != null)
        TextButton(
          onPressed: onTap,
          style: TextButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            foregroundColor: _Ui.green,
            textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          ),
          child: Text(action),
        ),
    ]),
  );

  Widget _categoryGrid(List<Category> categories, int? addressId) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: LayoutBuilder(builder: (context, box) {
      const gap = 10.0;
      final labelSize = MediaQuery.textScalerOf(context).scale(12);
      final minWidth = math.max(66.0, labelSize * 5.5);
      final maxColumns = box.maxWidth >= 540 ? 6 : 4;
      final columns = ((box.maxWidth + gap) / (minWidth + gap))
          .floor().clamp(1, maxColumns);
      final width = (box.maxWidth - gap * (columns - 1)) / columns;
      return Wrap(spacing: gap, runSpacing: 11, children: [
        for (final category in categories)
          SizedBox(
            key: ValueKey(category.id),
            width: width,
            child: _CategoryTile(
              category: category,
              onTap: () {
                if (_searching) _remember(_query);
                _openCatalogCategory(category, addressId);
              },
            ),
          ),
      ]);
    }),
  );

  Widget _bookingPopup({required bool pinned}) => ValueListenableBuilder<List<Map<String, dynamic>>>(
    valueListenable: _appointmentsOnHome,
    builder: (context, bookings, _) => AnimatedSize(
      duration: LocationLook.motion(context),
      alignment: Alignment.bottomCenter,
      curve: Curves.easeOutCubic,
      child: bookings.isEmpty ||
              (bookings.first['can_refresh'] == true || bookings.first['completion'] == true) != pinned
          ? const SizedBox.shrink()
          : _BookingPopup(
              booking: bookings.first,
              count: bookings.length,
              open: _openHomeBooking,
            ),
    ),
  );

  Future<void> _openHomeBooking() async {
    if (_showingAppointments) return;
    final current = _appointmentsOnHome.value;
    if (current.isEmpty) return;
    Map<String, dynamic>? selection;
    if (current.length == 1 && current.first['can_refresh'] != true && current.first['completion'] != true) {
      selection = current.first;
    } else {
      _showingAppointments = true;
      try {
        selection = await showModalBottomSheet<Map<String, dynamic>>(
          context: context,
          isScrollControlled: true,
          useSafeArea: true,
          showDragHandle: true,
          backgroundColor: Colors.white,
          constraints: BoxConstraints(
            maxWidth: 540, maxHeight: MediaQuery.sizeOf(context).height * .72,
          ),
          builder: (sheetContext) => SafeArea(
            top: false,
            child: ValueListenableBuilder<List<Map<String, dynamic>>>(
              valueListenable: _appointmentsOnHome,
              builder: (context, bookings, _) => ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                children: [
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      bookings.isEmpty
                          ? AirwayText.tr('No active bookings', 'कोई सक्रिय बुकिंग नहीं है')
                          : AirwayText.tr('Your bookings', 'आपकी बुकिंग'),
                      style: _Ui.section,
                    ),
                  ),
                  for (final card in bookings)
                    _Appointment(
                      key: ValueKey(card['booking_id']),
                      data: card,
                      refresh: () => _refreshServiceStartOtp(card['booking_id'] as int),
                      open: () => Navigator.of(sheetContext).pop(card),
                    ),
                ],
              ),
            ),
          ),
        );
      } finally {
        _showingAppointments = false;
      }
    }
    final chosen = selection;
    if (!mounted || chosen == null) return;
    final orderId = chosen['order_id'] as int?;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => orderId != null ? CustomerOrderScreen(orderId: orderId)
          : BookingTrackingScreen(bookingId: chosen['booking_id'] as int,
              serviceTitle: chosen['service_title'].toString(), initialStatus: chosen['status'].toString()),
    ));
    if (mounted) await _loadHomeOrders();
  }

  Widget _offerCarousel() {
    final t = AirwayText.tr;
    final adminBanners = _homeBanners;
    final fallbackTitles = [
      t('Clean Spaces, Happier Days', 'साफ़ घर, खुशहाल दिन'),
      t('Repairs Made Simple', 'मरम्मत अब आसान'),
      t('Professional Care at Your Doorstep', 'आपके घर पर प्रोफ़ेशनल सेवाएँ'),
    ];
    // A single campaign can rotate with real categories from the selected area.
    final highlights = adminBanners.length == 1
        ? _catalogCategories.where((category) =>
            category.displayTitle.trim().isNotEmpty &&
            category.displayTitle.trim().toLowerCase() != adminBanners.first.title.trim().toLowerCase() &&
            _categoryPhoto(category) != null).take(2).toList()
        : const <Category>[];
    final count = adminBanners.isEmpty
        ? fallbackTitles.length : adminBanners.length + highlights.length;
    final scale = MediaQuery.textScalerOf(context);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: SizedBox(
        height: math.max(150.0, 72.0 + scale.scale(18) * 2.3 + scale.scale(11) * 1.5),
        child: _OfferSlider(
          key: ValueKey((
            _addressId, adminBanners.map((item) => item.id).join(','),
            highlights.map((item) => item.id).join(','),
          )),
          count: count,
          busy: _openingService != null,
          itemBuilder: (context, index) {
            final banner = index < adminBanners.length ? adminBanners[index] : null;
            final category = highlights.isNotEmpty && index >= adminBanners.length
                ? highlights[index - adminBanners.length] : null;
            final title = banner?.title.trim().isNotEmpty == true
                ? banner!.title
                : category?.displayTitle ?? fallbackTitles[index % fallbackTitles.length];
            final imageUrl = banner?.image?.isNotEmpty == true
                ? banner!.image!
                : (category == null ? null : _categoryPhoto(category)) ?? _photoForBanner(title, index);
            final serviceId = banner?.linkServiceId;

            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Material(
                  color: const Color(0xFFE7F2EC),
                  child: InkWell(
                    onTap: () {
                      if (serviceId != null) {
                        _openServiceId(serviceId);
                      } else if (category != null) {
                        _openCatalogCategory(category, _addressId);
                      } else {
                        _openAllServices();
                      }
                    },
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Image.network(
                          imageUrl,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => Image.network(
                            _photoForBanner(title, index),
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) =>
                                const ColoredBox(color: Color(0xFF245C45)),
                          ),
                        ),
                        const DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.centerLeft,
                              end: Alignment.centerRight,
                              colors: [
                                Color(0xE6000000),
                                Color(0x88000000),
                                Colors.transparent,
                              ],
                              stops: [0, 0.58, 1],
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: SizedBox(
                              width: 225,
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 18,
                                      height: 1.15,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 7,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Colors.white,
                                      borderRadius: BorderRadius.circular(9),
                                    ),
                                    child: serviceId != null && _openingService == serviceId
                                        ? const SizedBox.square(
                                            dimension: 16,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2, color: _Ui.green,
                                            ),
                                          )
                                        : Text(
                                            t('Book Now', 'अभी बुक करें'),
                                            style: const TextStyle(
                                              color: _Ui.green,
                                              fontSize: 11,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _popularStrip(int? addressId) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (final service in _popularCatalogServices.take(10))
        Padding(
          padding: const EdgeInsets.only(right: 10),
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
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Row(children: [
      for (final service in _pastServices)
        Padding(
          padding: const EdgeInsets.only(right: 10),
          child: ActionChip(
            onPressed: () => _openServiceId(service.id),
            avatar: _openingService == service.id
                ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.replay_rounded, color: _Ui.green, size: 16),
            label: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 195),
              child: Text(service.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            labelStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: _Ui.green),
            backgroundColor: _Ui.pale, side: BorderSide.none,
            padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 6),
          ),
        ),
    ]),
  );

  Widget _recentStrip(List<catalog.ServiceVisit> visits) => LayoutBuilder(builder: (context, bounds) {
    final width = visits.length == 1
        ? bounds.maxWidth - 32
        : math.min(270.0, bounds.maxWidth * .74);
    return SingleChildScrollView(
      key: ValueKey(visits.first.service.id),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      scrollDirection: Axis.horizontal,
      child: Row(children: [
        for (final visit in visits) ...[
          if (visit.service.id != visits.first.service.id) const SizedBox(width: 10),
          SizedBox(
            width: width,
            child: _RecentService(
              service: visit.service,
              opening: _openingService == visit.service.id,
              onTap: () => _openServiceId(visit.service.id, previousAnswers: visit.answers),
            ),
          ),
        ],
      ]),
    );
  });

  Widget _homeShortcuts() {
    final t = AirwayText.tr;
    Future<void> open(Widget page) => Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => page));
    void payments() => open(const PaymentOptionsScreen());
    final shortcuts = <(IconData, String, VoidCallback)>[
      (Icons.favorite_border_rounded, t('Saved services', 'पसंदीदा सेवाएँ'), () async {
        await open(FavoriteServicesScreen(addressId: _addressId));
        if (mounted) await _loadFavorites();
      }),
      (Icons.receipt_long_rounded, t('Bills & refunds', 'बिल और रिफ़ंड'), payments),
      (Icons.location_on_outlined, t('Addresses', 'पते'), _selectAddress),
      (Icons.support_agent_rounded, t('Get help', 'सहायता लें'), () => open(HelpSupportScreen(
        onPrimaryAction: () => _selectTab(2), onSecondaryAction: payments))),
    ];
    return Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 14), child: LayoutBuilder(
      builder: (context, box) {
        final wideText = MediaQuery.textScalerOf(context).scale(13) > 17;
        final columns = box.maxWidth > 700 ? 4 : wideText || box.maxWidth < 284 ? 1 : 2;
        return Wrap(spacing: 8, runSpacing: 8, children: [
          for (final entry in shortcuts)
            SizedBox(width: (box.maxWidth - (columns - 1) * 8) / columns,
              child: AirLift(child: Material(color: _Ui.soft, borderRadius: BorderRadius.circular(14), clipBehavior: Clip.antiAlias,
                child: InkWell(onTap: entry.$3, child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 14),
                  child: Row(children: [
                    Icon(entry.$1, size: 19, color: _Ui.green),
                    const SizedBox(width: 8),
                    Expanded(child: Text(entry.$2, style: _Ui.small.copyWith(fontWeight: FontWeight.w600, color: _Ui.ink))),
                  ]),
                ))))),
        ]);
      },
    ));
  }

  Widget _referralCard() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
    child: Material(
      color: LocationLook.forest,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const AccountReferralsScreen()),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          child: Row(children: [
            const CircleAvatar(
              backgroundColor: Color(0x1CFFFFFF), radius: 18,
              child: Icon(Icons.card_giftcard_rounded, color: Colors.white, size: 19),
            ),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(AirwayText.tr('Invite a friend', 'दोस्त को आमंत्रित करें'),
                  style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700)),
              const SizedBox(height: 3),
              Text(AirwayText.tr('See referral details', 'रेफ़रल की जानकारी देखें'),
                  style: const TextStyle(color: Color(0xFFD9E8DE), fontSize: 11.5)),
            ])),
            const Icon(Icons.arrow_forward_rounded, size: 18, color: Colors.white),
          ]),
        ),
      ),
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

  Future<void> _openCart() async {
    _searchFocus.unfocus();
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => const CustomerCartScreen(),
    ));
    if (mounted) {
      unawaited(CustomerCartState.refresh());
      unawaited(_loadHomeOrders());
    }
  }

  Widget _bookings() => BookingListScreen(
    onBookNew: _openAllServices,
    onBack: () => _selectTab(0),
  );

  Widget _buildWorkerHomeStatusCard() {
    final t = AirwayText.tr;
    final pending = _workerStatus == 'pending';
    final approved = _workerStatus == 'approved';
    final title = approved
        ? t('Continue as worker', 'वर्कर के रूप में जारी रखें')
        : _application.needsPhoto
            ? t('Finish your profile photo', 'प्रोफ़ाइल फ़ोटो जोड़ें')
            : _application.needsId
                ? t('Complete ID upload', 'पहचान पत्र अपलोड करें')
                : pending && _application.documentsKnown
                    ? t('Worker application under review', 'वर्कर आवेदन की समीक्षा जारी है')
                    : t('View worker application', 'वर्कर आवेदन देखें');
    const radius = BorderRadius.all(Radius.circular(12));
    return Material(
      color: _Ui.soft, borderRadius: radius,
      child: InkWell(
        borderRadius: radius,
        onTap: approved ? _switchToWorkerMode : _goToWorkerApplication,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(children: [
              Icon(
                approved ? Icons.work_outline_rounded : Icons.assignment_outlined,
                color: _Ui.green, size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(child: Text(
                title,
                style: const TextStyle(color: _Ui.ink, fontSize: 12, fontWeight: FontWeight.w600),
              )),
              const Icon(Icons.chevron_right_rounded, size: 18, color: _Ui.green),
            ]),
          ),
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
    if (AirMotion.reduced(context)) {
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
    if (AirMotion.reduced(context)) {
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

/// Fetch the address-specific catalogue once per search, then filter as the
/// user types. Prices and availability still come from the service detail API.
class _ServiceMatches extends StatefulWidget {
  const _ServiceMatches({
    super.key, required this.addressId, required this.query,
    required this.hasCategories, required this.onPick, required this.onBrowse,
  });
  final int? addressId;
  final String query;
  final bool hasCategories;
  final VoidCallback onBrowse;
  final ValueChanged<Service> onPick;

  @override
  State<_ServiceMatches> createState() => _ServiceMatchesState();
}

class _ServiceMatchesState extends State<_ServiceMatches> {
  static const _page = 6;
  int _limit = _page;
  late Future<List<ServiceSearchEntry>> _services = _index();

  Future<List<ServiceSearchEntry>> _index() async {
    final items = await CatalogApi.listServices(addressId: widget.addressId);
    return [for (final item in items) if (item.isAvailable) ServiceSearchEntry(item)];
  }

  @override
  void didUpdateWidget(_ServiceMatches oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.query != widget.query) _limit = _page;
    if (oldWidget.addressId != widget.addressId) _services = _index();
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: FutureBuilder<List<ServiceSearchEntry>>(
        future: _services,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return LinearProgressIndicator(semanticsLabel: t('Searching services', 'सेवाएँ खोज रहे हैं'));
          }
          if (snapshot.hasError) {
            return CustomerMessage(icon: Icons.cloud_off_outlined,
              title: t('Could not load services', 'सेवाएँ नहीं मिल पाईं'),
              detail: t('Check your connection and try again.', 'कनेक्शन जाँचकर फिर कोशिश करें।'),
              action: t('Retry', 'फिर कोशिश करें'), onPressed: () => setState(() => _services = _index()));
          }
          final matches = searchServices(snapshot.data ?? const <ServiceSearchEntry>[], widget.query);
          if (matches.isEmpty) {
            return widget.hasCategories ? const SizedBox.shrink() : CustomerMessage(
              icon: Icons.search_off_rounded,
              title: t('No matching services', 'ऐसी कोई सेवा नहीं मिली'),
              detail: t('Try a shorter name or explore another category.', 'छोटा नाम लिखें या दूसरी श्रेणी चुनें।'),
              action: t('Browse all services', 'सभी सेवाएँ देखें'), onPressed: widget.onBrowse);
          }
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Semantics(liveRegion: true, child: Text(t('Services · ${matches.length}', 'सेवाएँ · ${matches.length}'),
                style: _Ui.section)),
            const SizedBox(height: 10),
            CustomerPanel(padding: EdgeInsets.zero, child: Column(children: [
              for (int i = 0; i < math.min(_limit, matches.length); i++) ...[
                if (i > 0) const Divider(indent: 78, height: 1, color: CustomerUi.line),
                _result(matches[i]),
              ],
              if (_limit < matches.length)
                TextButton.icon(onPressed: () => setState(() => _limit += _page),
                  icon: const Icon(Icons.expand_more_rounded),
                  label: Text(t('Show more services', 'और सेवाएँ देखें'))),
            ])),
          ]);
        },
      ),
    );
  }

  Widget _result(Service item) {
    final minutes = item.durationMinutes;
    final t = AirwayText.tr;
    return InkWell(key: ValueKey(item.id), onTap: () => widget.onPick(item),
      child: Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        child: Row(children: [
          ClipRRect(borderRadius: BorderRadius.circular(13),
            child: SizedBox.square(dimension: 54,
              child: _HomeImage(url: _serviceImage(item), title: item.categoryRootName, service: item))),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(item.displayTitle, maxLines: 2, overflow: TextOverflow.ellipsis, style: CustomerUi.title),
            if (item.categoryName.isNotEmpty)
              Text(item.categoryName, style: CustomerUi.detail, maxLines: 1, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 3),
            Wrap(spacing: 8, children: [
              Text(_servicePrice(item), style: CustomerUi.action),
              if (minutes > 0) Text(t('$minutes min', '$minutes मिनट'), style: CustomerUi.detail),
            ]),
          ])),
          const Icon(Icons.chevron_right_rounded, size: 21, color: CustomerUi.sub),
        ]),
      ));
  }
}
