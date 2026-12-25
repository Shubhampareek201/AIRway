import 'dart:async';

import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart' show LatLng;

import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/features/location/data/location_api.dart';

import 'location_widgets.dart';

class _Place {
  _Place(this.name, this.type, this.point);
  final String name;
  final String type;
  final LatLng? point;
}

/// Local results can be shown while the external provider is still loading.
class AddressSuggestions extends StatefulWidget {
  const AddressSuggestions({
    super.key, required this.query, required this.mapCenter,
    required this.onPick, required this.onMap,
  });

  final String query;
  final LatLng mapCenter;
  final ValueChanged<ServicePin> onPick;
  final VoidCallback onMap;

  @override
  State<AddressSuggestions> createState() => _AddressSuggestionsState();
}

class _AddressSuggestionsState extends State<AddressSuggestions> {
  Timer? _debounce;
  int _version = 0;
  int _waiting = 0;
  int _failed = 0;
  final _sources = <String, List<_Place>>{};

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void didUpdateWidget(AddressSuggestions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.query != oldWidget.query || widget.mapCenter != oldWidget.mapCenter) {
      _schedule();
    }
  }

  void _schedule() {
    _debounce?.cancel();
    final version = ++_version;
    _sources.clear();
    _failed = 0;
    final query = widget.query;
    _waiting = query.length < 2 ? 0 : (query.length < 3 ? 1 : 2);
    if (_waiting == 0) return;
    _debounce = Timer(const Duration(milliseconds: 320), () {
      final q = Uri.encodeQueryComponent(query);
      _fetch('search', 'q=$q', version);
      if (query.length >= 3) {
        final center = widget.mapCenter;
        _fetch('autocomplete', 'q=$q&lat=${center.latitude}&lon=${center.longitude}', version);
      }
    });
  }

  Future<void> _fetch(String source, String params, int version) async {
    try {
      final data = await LocationApi.request('/api/v1/auth/locations/$source/?$params');
      if (!mounted || version != _version) return;
      if (data is! Map || data['results'] is! List) throw const FormatException();
      final places = <_Place>[];
      for (final row in (data['results'] as List).whereType<Map>()) {
        final name = (row['display_name'] ?? row['name'] ?? '').toString().trim();
        if (name.isNotEmpty) {
          places.add(_Place(name, '${row['type']}', addressPoint(row)));
        }
      }
      _sources[source] = places;
    } catch (_) {
      if (mounted && version == _version) _failed++;
    } finally {
      if (mounted && version == _version) setState(() => _waiting--);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final unique = <String, _Place>{};
    for (final source in ['search', 'autocomplete']) {
      for (final place in _sources[source] ?? const <_Place>[]) {
        final key = place.name.toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
        if (unique[key]?.point == null) unique[key] = place;
      }
    }
    final places = [
      ...unique.values.where((p) => p.point != null),
      ...unique.values.where((p) => p.point == null),
    ];
    final empty = places.isEmpty && _waiting == 0;
    final incomplete = _failed > 0 && _waiting == 0;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(t('Places', 'जगहें'), style: LocationLook.title),
      const SizedBox(height: 12),
      if (_waiting > 0)
        LinearProgressIndicator(
          minHeight: 3,
          semanticsLabel: t('Searching for places', 'जगहें खोज रहे हैं'),
        ),
      if (places.isNotEmpty)
        Material(
          color: Colors.white,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: LocationLook.outline),
          ),
          child: Column(children: [
            for (int i = 0; i < places.length; i++) ...[
              if (i > 0) const Divider(height: 1, indent: 72, color: LocationLook.outline),
              _placeTile(places[i]),
            ],
          ]),
        ),
      if (empty || incomplete)
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
              widget.query.length < 2
                  ? t('Type at least two characters.', 'कम से कम दो अक्षर लिखें।')
                  : incomplete
                      ? t('Some places could not be loaded. Try again or use the map.',
                          'कुछ जगहें नहीं मिल पाईं। दोबारा कोशिश करें या मैप का उपयोग करें।')
                      : widget.query.length == 2
                          ? t('Type one more character for street results.', 'सड़क खोजने के लिए एक और अक्षर लिखें।')
                          : t('No matches. Try a nearby landmark or PIN code.',
                              'कोई जगह नहीं मिली। पास की कोई जगह या पिन कोड खोजें।'),
              style: const TextStyle(color: LocationLook.muted, height: 1.45),
            ),
            Wrap(children: [
              if (incomplete)
                TextButton.icon(
                  onPressed: () => setState(_schedule),
                  icon: const Icon(Icons.refresh_rounded),
                  label: Text(t('Retry', 'फिर कोशिश करें')),
                ),
              if (empty)
                TextButton.icon(
                  onPressed: widget.onMap,
                  icon: const Icon(Icons.map_outlined),
                  label: Text(t('Choose on map', 'मैप पर चुनें')),
                ),
            ]),
          ]),
        ),
    ]);
  }

  Widget _placeTile(_Place place) {
    final t = AirwayText.tr;
    final point = place.point;
    final parts = place.name.split(',');
    final detail = parts.skip(1).join(',').trim();
    final pinNeeded = t('No pin available. Choose on map', 'पिन उपलब्ध नहीं है। मैप पर चुनें');
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(vertical: 6, horizontal: 14),
      leading: PlaceIcon(switch (place.type) {
        'city' => Icons.location_city_rounded,
        'zone' => Icons.home_work_outlined,
        _ => Icons.place_outlined,
      }),
      title: Text(parts.first.trim(), style: const TextStyle(
        color: LocationLook.forest, fontSize: 16, fontWeight: FontWeight.w700,
      )),
      subtitle: detail.isEmpty && point != null ? null : Text(
        [if (detail.isNotEmpty) detail, if (point == null) pinNeeded].join('\n'),
        style: const TextStyle(color: LocationLook.muted, height: 1.4),
      ),
      trailing: Icon(point == null ? Icons.map_outlined : Icons.north_west_rounded,
        size: 19, color: LocationLook.muted),
      onTap: point == null ? widget.onMap : () => widget.onPick(ServicePin(point, place.name)),
    );
  }
}
