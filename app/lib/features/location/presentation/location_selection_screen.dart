import 'dart:async';

import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart' as ll;
import 'package:maplibre_gl/maplibre_gl.dart' as ml;

import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/features/customer/presentation/customer_home_screen.dart';
import 'package:airway/features/location/data/location_api.dart';

import 'address_details_screen.dart';
import 'address_picker_screen.dart';
import 'location_map.dart';
import 'location_widgets.dart';

class LocationSelectionScreen extends StatefulWidget {
  const LocationSelectionScreen({
    super.key, this.initialLocation, this.initialAddress = '',
    this.startWithGps = false, this.forBooking = false, this.pinOnly = false,
  });

  final ll.LatLng? initialLocation;
  final String initialAddress;
  final bool startWithGps;
  final bool forBooking;
  final bool pinOnly;

  @override
  State<LocationSelectionScreen> createState() => _LocationSelectionScreenState();
}

class _LocationSelectionScreenState extends State<LocationSelectionScreen> {
  ml.MapLibreMapController? _map;
  late ll.LatLng _point;
  late double _zoom;
  late String _address;
  bool _ready = false;
  bool _slow = false;
  bool _moving = false;
  bool _locating = false;
  bool _finding = false;
  bool _opening = false;
  bool _precise = false;
  int _epoch = 0, _gpsRequest = 0, _lookup = 0;
  Timer? _mapTimeout, _debounce, _settle;
  ServicePin? _destination;
  String? _resolved;

  @override
  void initState() {
    super.initState();
    _point = widget.initialLocation ?? initialMapCenter;
    _address = widget.initialAddress.trim();
    _zoom = widget.initialLocation == null ? 14 : 17;
    _precise = _address.isNotEmpty && widget.initialLocation != null;
    if (_precise) _resolved = _key(_point);
    _waitForMap();
    if (widget.startWithGps) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _locate();
      });
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _mapTimeout?.cancel();
    _settle?.cancel();
    super.dispose();
  }

  String _key(ll.LatLng p) =>
      '${p.latitude.toStringAsFixed(6)},${p.longitude.toStringAsFixed(6)}';

  void _waitForMap() {
    _mapTimeout?.cancel();
    _mapTimeout = Timer(const Duration(seconds: 12), () {
      if (mounted && !_ready) setState(() => _slow = true);
    });
  }

  void _reload() {
    _settle?.cancel();
    setState(() {
      _destination = null;
      _map = null;
      _ready = _moving = _slow = false;
      _epoch++;
    });
    _waitForMap();
  }

  void _lookupAddress() {
    if (_resolved == _key(_point)) return;
    _debounce?.cancel();
    final request = ++_lookup;
    final point = _point;
    setState(() {
      _finding = true;
      _resolved = null;
      _address = '';
    });
    _debounce = Timer(const Duration(milliseconds: 420), () async {
      String address = '';
      try {
        final result = await LocationApi.reverse(point.latitude, point.longitude)
            .timeout(const Duration(seconds: 7));
        address = (result['formatted'] ?? '').toString().trim();
      } catch (_) {
        // Keep the user's pin available for manual address entry.
      }
      if (!mounted || request != _lookup || _moving) return;
      setState(() {
        _resolved = _key(point);
        _address = address;
        _finding = false;
      });
    });
  }

  void _startedMoving() {
    if (_moving || !_ready || !mounted) return;
    _settle?.cancel();
    _debounce?.cancel();
    _lookup++;
    setState(() {
      _moving = true;
      _finding = false;
    });
  }

  void _idle() {
    if (!mounted || !_ready) return;
    _settle?.cancel();
    final camera = _map?.cameraPosition;
    final next = camera == null
        ? _point : ll.LatLng(camera.target.latitude, camera.target.longitude);
    final destination = _destination;
    final label = destination != null &&
        (destination.point.latitude - next.latitude).abs() < .00001 &&
        (destination.point.longitude - next.longitude).abs() < .00001
        ? destination.address : '';
    setState(() {
      _moving = false;
      _point = next;
      _zoom = camera?.zoom ?? _zoom;
      _destination = null;
      if (label.isNotEmpty) {
        _address = label;
        _resolved = _key(next);
        _finding = false;
      }
    });
    if (!_finding) _lookupAddress();
  }

  Future<void> _move(ServicePin pin, {double zoom = 17}) async {
    if (!mounted) return;
    final controller = _map;
    if (!_ready || controller == null) {
      _debounce?.cancel();
      _lookup++;
      _point = pin.point;
      _zoom = zoom;
      _address = pin.address;
      _precise = true;
      _finding = false;
      _resolved = _address.isEmpty ? null : _key(_point);
      _reload();
      _lookupAddress();
      return;
    }
    _destination = pin;
    _startedMoving();
    final camera = ml.CameraUpdate.newLatLngZoom(
      ml.LatLng(pin.point.latitude, pin.point.longitude), zoom,
    );
    try {
      if (MediaQuery.disableAnimationsOf(context)) {
        await controller.moveCamera(camera);
      } else {
        await controller.animateCamera(camera, duration: const Duration(milliseconds: 400));
      }
      // Moving to an unchanged position may produce no camera event.
      if (mounted && _moving && identical(_destination, pin)) {
        _settle?.cancel();
        _settle = Timer(const Duration(seconds: 1), () {
          if (mounted && !controller.isCameraMoving) _idle();
        });
      }
    } catch (_) {
      if (!mounted || !identical(_destination, pin)) return;
      _destination = null;
      _idle();
      _notice(AirwayText.tr('Could not move the map. Try again.', 'मैप नहीं बदल सका। फिर कोशिश करें।'));
    }
  }

  void _notice(String message, {Future<bool> Function()? settings}) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(message),
        action: settings == null ? null : SnackBarAction(
          label: AirwayText.tr('Settings', 'सेटिंग्स'),
          onPressed: () async {
            try { await settings(); } catch (_) { /* Device settings may not be available. */ }
          },
        ),
      ));
  }

  Future<void> _locate() async {
    if (_locating || _opening) return;
    final request = ++_gpsRequest;
    bool active() => mounted && request == _gpsRequest;
    final t = AirwayText.tr;
    setState(() => _locating = true);
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!active()) return;
      if (!enabled) {
        _notice(t('Turn on location or search for an address.', 'लोकेशन चालू करें या पता खोजें।'),
            settings: Geolocator.openLocationSettings);
        return;
      }
      var permission = await Geolocator.checkPermission();
      if (!active()) return;
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (!active()) return;
      if (permission == LocationPermission.deniedForever) {
        _notice(t('Allow location in app settings or use search.',
            'ऐप सेटिंग्स में लोकेशन की अनुमति दें या पता खोजें।'), settings: Geolocator.openAppSettings);
        return;
      }
      if (permission != LocationPermission.whileInUse && permission != LocationPermission.always) {
        _notice(t('Location access denied. Search or move the map.',
            'लोकेशन की अनुमति नहीं मिली। पता खोजें या मैप खिसकाएँ।'));
        return;
      }
      final gps = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 15),
        ),
      );
      if (active()) await _move(ServicePin(ll.LatLng(gps.latitude, gps.longitude), ''));
    } catch (_) {
      if (active()) _notice(t('Location unavailable. Search for a nearby landmark.',
          'लोकेशन नहीं मिल पाई। पास की कोई जगह खोजें।'));
    } finally {
      if (active()) setState(() => _locating = false);
    }
  }

  Future<void> _search({bool focus = true}) async {
    if (_opening) return;
    _gpsRequest++;
    setState(() => _locating = false);
    final result = await Navigator.push<AddressPickerResult>(
      context,
      MaterialPageRoute(builder: (_) => AddressPickerScreen(
        mapCenter: _point, focusSearch: focus, pinOnly: widget.pinOnly, forBooking: widget.forBooking,
      )),
    );
    if (!mounted || result == null) return;
    if (result.savedAddress != null) {
      _finish(result.savedAddress!);
    } else if (result.useGps) {
      await _locate();
    } else if (result.pin != null) {
      await _move(result.pin!);
    }
  }

  bool get _canConfirm => (_ready || (_slow && _precise)) &&
      !_moving && !_locating && !_finding && !_opening;

  Future<void> _confirm() async {
    if (!_canConfirm || (_map?.isCameraMoving ?? false)) return;
    final pin = ServicePin(_point, _address);
    if (widget.pinOnly) {
      Navigator.pop(context, pin);
      return;
    }
    setState(() => _opening = true);
    try {
      final saved = await Navigator.push<Map<String, dynamic>>(
        context,
        MaterialPageRoute(builder: (_) => AddressDetailsScreen(
          pin: pin, forBooking: widget.forBooking,
        )),
      );
      if (mounted && saved != null) _finish(saved);
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  void _finish(Map<String, dynamic> address) {
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.pop(address);
    } else {
      // This map is the first route only during initial address setup.
      navigator.pushAndRemoveUntil(
        MaterialPageRoute<void>(builder: (_) => const CustomerHomeScreen()), (_) => false,
      );
    }
  }

  Widget _mapView() {
    final epoch = _epoch;
    return LocationMap(
      ready: _ready, slow: _slow, moving: _moving, locating: _locating,
      pinOnly: widget.pinOnly, onSearch: _search, onSaved: () => _search(focus: false),
      onLocate: _locate, onReload: _reload,
      onZoom: (delta) => _move(ServicePin(_point, _address),
          zoom: (_zoom + delta).clamp(3.0, 19.0).toDouble()),
      map: ml.MapLibreMap(
        key: ValueKey(epoch),
        styleString: 'https://tiles.openfreemap.org/styles/liberty',
        initialCameraPosition: ml.CameraPosition(
          target: ml.LatLng(_point.latitude, _point.longitude), zoom: _zoom,
        ),
        trackCameraPosition: true,
        tiltGesturesEnabled: false,
        rotateGesturesEnabled: false,
        onMapCreated: (controller) {
          if (mounted && epoch == _epoch) _map = controller;
        },
        onStyleLoadedCallback: () {
          if (!mounted || epoch != _epoch) return;
          _mapTimeout?.cancel();
          setState(() {
            _ready = true;
            _slow = false;
          });
          _idle();
        },
        onMapClick: (_, location) {
          if (mounted && epoch == _epoch) {
            _gpsRequest++;
            setState(() => _locating = false);
            _move(ServicePin(ll.LatLng(location.latitude, location.longitude), ''), zoom: _zoom);
          }
        },
        onCameraMove: (position) {
          if (!mounted || epoch != _epoch || !_ready) return;
          if (_locating && _destination == null) {
            _gpsRequest++;
            setState(() => _locating = false);
          }
          _startedMoving();
        },
        onCameraIdle: () {
          if (epoch == _epoch) _idle();
        },
      ),
    );
  }

  Widget _panel(bool compact) {
    final t = AirwayText.tr;
    final loading = _locating || _moving || _finding || (!_ready && !_slow);
    final message = _locating
        ? t('Locating you…', 'लोकेशन ढूँढ रहे हैं…')
        : _moving ? t('Release to place the pin', 'पिन लगाने के लिए मैप छोड़ें')
        : _finding ? t('Finding the address…', 'पता ढूँढ रहे हैं…')
        : !_ready && !_slow ? t('Opening the map…', 'मैप खुल रहा है…')
        : !_ready && !_precise ? t('Try reloading the map, search or use GPS.',
            'मैप फिर खोलें, पता खोजें या GPS इस्तेमाल करें।')
        : _address.isNotEmpty ? _address
        : t('Pin selected. Enter your address in the next step.',
            'पिन लग गया। अगले चरण में अपना पता लिखें।');
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(20, compact ? 12 : 20, 20, compact ? 10 : 18),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 540),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min,
              children: [
            Row(children: [
              const PlaceIcon(Icons.location_on_outlined, active: true),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(t('Service location', 'सेवा की जगह'), style: LocationLook.title),
                if (!compact)
                  Text(t('Tap or move the map to adjust the pin.', 'पिन बदलने के लिए मैप पर टैप करें या खिसकाएँ।'),
                      style: const TextStyle(color: LocationLook.muted, fontSize: 13)),
              ])),
            ]),
            const SizedBox(height: 12),
            ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: MediaQuery.textScalerOf(context).scale(15) * (compact ? 2.8 : 4.2),
              ),
              child: Semantics(
                liveRegion: true,
                child: AnimatedSwitcher(
                  duration: LocationLook.motion(context),
                  layoutBuilder: (current, previous) => Stack(
                    alignment: Alignment.centerLeft, children: [...previous, if (current != null) current],
                  ),
                  child: Text(message, key: ValueKey(message), maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: loading ? LocationLook.muted : LocationLook.forest,
                        fontWeight: FontWeight.w600, height: 1.4, fontSize: 15,
                      )),
                ),
              ),
            ),
            SizedBox(height: compact ? 12 : 18),
            LocationButton(
              text: widget.pinOnly ? t('Use this pin', 'यह पिन चुनें')
                  : t('Confirm location', 'लोकेशन पक्की करें'),
              onPressed: _canConfirm ? _confirm : null,
              busy: _finding || _locating || _opening,
            ),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: LocationLook.paper,
      body: SafeArea(child: LayoutBuilder(builder: (context, size) {
        final landscape = size.maxWidth > 570 && size.maxWidth > size.maxHeight * 1.25;
        if (landscape) {
          return Row(children: [
            Expanded(child: _mapView()),
            SizedBox(width: (size.maxWidth * .4).clamp(270, 420).toDouble(), child: _panel(true)),
          ]);
        }
        return Column(children: [
          Expanded(child: _mapView()),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: size.maxHeight * .45),
            child: _panel(size.maxHeight < 610),
          ),
        ]);
      })),
    );
  }
}
