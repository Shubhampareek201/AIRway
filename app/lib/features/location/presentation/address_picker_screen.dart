import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:share_plus/share_plus.dart';

import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/features/location/data/location_api.dart';

import 'address_details_screen.dart';
import 'address_search_screen.dart';
import 'location_selection_screen.dart';
import 'location_widgets.dart';

class AddressPickerResult {
  const AddressPickerResult({this.savedAddress, this.pin, this.useGps = false});
  final Map<String, dynamic>? savedAddress;
  final ServicePin? pin;
  final bool useGps;
}

/// Home changes the account default. Booking and cart only choose for that order.
Future<Map<String, dynamic>?> chooseServiceAddress(
  BuildContext context, {
  Map<String, dynamic>? current,
  bool forBooking = false,
}) async {
  final center = addressPoint(current) ?? initialMapCenter;
  final result = await Navigator.of(context).push<AddressPickerResult>(
    MaterialPageRoute(builder: (_) => AddressPickerScreen(
      mapCenter: center,
      forBooking: forBooking,
      selectedId: current?['id'],
    )),
  );
  if (!context.mounted || result == null) return null;
  if (result.savedAddress != null) return result.savedAddress;
  return Navigator.of(context).push<Map<String, dynamic>>(
    MaterialPageRoute(builder: (_) => LocationSelectionScreen(
      initialLocation: result.pin?.point ?? addressPoint(current),
      initialAddress: result.pin?.address ?? '',
      startWithGps: result.useGps,
      forBooking: forBooking,
    )),
  );
}

class AddressPickerScreen extends StatefulWidget {
  const AddressPickerScreen({
    super.key, required this.mapCenter, this.forBooking = false,
    this.selectedId, this.focusSearch = false, this.pinOnly = false,
  });

  final LatLng mapCenter;
  final bool forBooking;
  final Object? selectedId;
  final bool focusSearch;
  final bool pinOnly;

  @override
  State<AddressPickerScreen> createState() => _AddressPickerScreenState();
}

enum _Action { edit, share, makeDefault, delete }

class _AddressPickerScreenState extends State<AddressPickerScreen> {
  final _search = TextEditingController();
  final _focus = FocusNode();
  final _inputKey = GlobalKey();
  final _scroll = ScrollController();
  List<Map<String, dynamic>> _addresses = [];
  bool _loading = false;
  bool _failed = false;
  Object? _busyId;
  String _query = '';
  int _loadVersion = 0;

  @override
  void initState() {
    super.initState();
    if (!widget.pinOnly) _load();
  }

  @override
  void dispose() {
    _search.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (!mounted || widget.pinOnly) return;
    final version = ++_loadVersion;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final list = await LocationApi.addresses();
      if (!mounted || version != _loadVersion) return;
      setState(() => _addresses = list);
    } catch (_) {
      if (mounted && version == _loadVersion) setState(() => _failed = true);
    } finally {
      if (mounted && version == _loadVersion) setState(() => _loading = false);
    }
  }

  void _notice(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  void _finish(AddressPickerResult result) {
    if (!mounted || _busyId != null) return;
    _focus.unfocus();
    Navigator.pop(context, result);
  }

  Future<void> _pick(Map<String, dynamic> address, {bool stay = false}) async {
    if (_busyId != null) return;
    final t = AirwayText.tr;
    if (addressPoint(address) == null) {
      if (widget.forBooking) {
        _notice(t('Edit the map pin in Manage addresses or add a new address.',
            'पते प्रबंधित करें में पिन ठीक करें या नया पता जोड़ें।'));
      } else {
        await _edit(address);
      }
      return;
    }
    if (widget.forBooking && address['is_serviceable'] == false) {
      _notice(t('We do not serve this pin yet. Choose another address.',
          'अभी इस पिन पर सेवा उपलब्ध नहीं है। दूसरा पता चुनें।'));
      return;
    }
    if (widget.forBooking || address['is_default'] == true) {
      _finish(AddressPickerResult(savedAddress: address));
      return;
    }
    setState(() => _busyId = address['id']);
    try {
      final selected = await LocationApi.setDefault(address['id']);
      if (!mounted) return;
      if (stay) {
        await _load();
        _notice(t('Default address updated.', 'डिफ़ॉल्ट पता बदल गया है।'));
      } else {
        Navigator.pop(context, AddressPickerResult(savedAddress: selected));
      }
    } catch (_) {
      _notice(t('Could not select this address. Try again.', 'पता नहीं चुन पाए। फिर से कोशिश करें।'));
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _edit(Map<String, dynamic> address) async {
    _focus.unfocus();
    final point = addressPoint(address);
    final updated = await Navigator.push<Map<String, dynamic>>(
      context,
      MaterialPageRoute(builder: (_) => AddressDetailsScreen(
        pin: point == null ? null : ServicePin(point, '${address['full_address'] ?? ''}'),
        existingAddress: address,
      )),
    );
    if (!mounted || updated == null) return;
    _notice(AirwayText.tr('Address updated.', 'पता अपडेट हो गया है।'));
    await _load();
  }

  Future<void> _delete(Map<String, dynamic> address) async {
    final t = AirwayText.tr;
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(t('Delete this address?', 'यह पता हटाएँ?')),
        content: Text(addressText(address)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t('Cancel', 'रद्द करें'))),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AirwayColors.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(t('Delete', 'हटाएँ')),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    setState(() => _busyId = address['id']);
    try {
      await LocationApi.request('/api/v1/auth/addresses/${address['id']}/', method: 'DELETE');
      if (!mounted) return;
      setState(() => _addresses.removeWhere((a) => a['id'] == address['id']));
      await _load();
      _notice(t('Address deleted.', 'पता हटा दिया गया है।'));
    } catch (_) {
      _notice(t('Could not delete the address. Try again.', 'पता नहीं हटा पाए। फिर कोशिश करें।'));
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _share(Map<String, dynamic> address, BuildContext anchor) async {
    if (!anchor.mounted) return;
    final box = anchor.findRenderObject() as RenderBox?;
    try {
      await SharePlus.instance.share(ShareParams(
        text: addressText(address),
        sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size,
      ));
    } catch (_) {
      _notice(AirwayText.tr('Unable to share this address.', 'पता शेयर नहीं हो सका।'));
    }
  }

  Widget _actions(Map<String, dynamic> address) {
    final t = AirwayText.tr;
    PopupMenuItem<_Action> item(_Action action, IconData icon, String title) {
      final color = action == _Action.delete ? AirwayColors.error : LocationLook.forest;
      return PopupMenuItem(
        value: action,
        child: Row(children: [
          Icon(icon, size: 21, color: color),
          const SizedBox(width: 12),
          Flexible(child: Text(title, style: TextStyle(color: color))),
        ]),
      );
    }

    return Builder(builder: (anchor) => PopupMenuButton<_Action>(
      tooltip: t('Manage address', 'पता प्रबंधित करें'),
      icon: const Icon(Icons.more_horiz_rounded, color: LocationLook.forest),
      color: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      onSelected: (action) {
        if (!mounted || _busyId != null) return;
        switch (action) {
          case _Action.edit: _edit(address);
          case _Action.share: _share(address, anchor);
          case _Action.makeDefault: _pick(address, stay: true);
          case _Action.delete: _delete(address);
        }
      },
      itemBuilder: (_) => [
        item(_Action.edit, Icons.edit_outlined, t('Edit address', 'पता बदलें')),
        if (address['is_default'] != true)
          item(_Action.makeDefault, Icons.star_border_rounded, t('Set as default', 'डिफ़ॉल्ट बनाएँ')),
        item(_Action.share, Icons.ios_share_rounded, t('Share', 'शेयर करें')),
        item(_Action.delete, Icons.delete_outline_rounded, t('Delete', 'हटाएँ')),
      ],
    ));
  }

  void _updateQuery(String value) {
    if (_scroll.hasClients && _scroll.offset > 0) _scroll.jumpTo(0);
    setState(() => _query = value);
  }

  void _openMap() => _finish(const AddressPickerResult());

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final query = _query.trim();
    final words = query.toLowerCase().split(RegExp(r'\s+'));
    final matches = _addresses.where((a) {
      final text = [addressLabel(a['label']), a['label'], addressText(a), a['city_name'] ?? '', a['zone_name'] ?? '']
          .join(' ').toLowerCase();
      return words.every((word) => text.contains(word));
    }).toList();
    final busy = _busyId != null;

    return PopScope<AddressPickerResult>(
      canPop: !busy,
      child: Scaffold(
        backgroundColor: LocationLook.paper,
        body: SafeArea(
          top: false,
          child: LayoutBuilder(builder: (context, bounds) => Column(children: [
            LocationHeader(
              short: bounds.maxHeight < 265,
              title: widget.pinOnly ? t('Find a place', 'जगह खोजें')
                  : t('Choose an address', 'पता चुनें'),
              locked: busy,
              bottom: TextField(
                key: _inputKey,
                focusNode: _focus,
                controller: _search,
                autofocus: widget.focusSearch,
                enabled: !busy,
                autocorrect: false,
                inputFormatters: [LengthLimitingTextInputFormatter(150)],
                textInputAction: TextInputAction.search,
                onChanged: _updateQuery,
                onSubmitted: (_) => _focus.unfocus(),
                decoration: InputDecoration(
                  fillColor: Colors.white,
                  hintText: t('Area, landmark or PIN code', 'इलाका, पास की जगह या पिन कोड'),
                  hintStyle: const TextStyle(color: LocationLook.muted, fontSize: 15),
                  prefixIcon: const Icon(Icons.search_rounded, color: LocationLook.forest),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
                  suffixIcon: _query.isEmpty ? null : IconButton(
                    tooltip: t('Clear search', 'खोज हटाएँ'),
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () {
                      _search.clear();
                      _updateQuery('');
                      _focus.requestFocus();
                    },
                  ),
                ),
              ),
            ),
            Expanded(child: AbsorbPointer(
              absorbing: busy,
              child: RefreshIndicator(
                onRefresh: _load,
                notificationPredicate: (event) => !widget.pinOnly && event.depth == 0,
                child: ListView(
                  controller: _scroll,
                  physics: const AlwaysScrollableScrollPhysics(),
                  keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.fromLTRB(16, 20, 16, 24),
                  children: [
                    Center(child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 608),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        if (query.isEmpty) ...[
                          Material(
                            color: Colors.white,
                            clipBehavior: Clip.antiAlias,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(20),
                              side: const BorderSide(color: LocationLook.outline),
                            ),
                            child: Column(children: [
                              _quickAction(Icons.my_location_rounded,
                                  t('Use current location', 'मौजूदा लोकेशन लें'),
                                  () => _finish(const AddressPickerResult(useGps: true))),
                              const Divider(height: 1, indent: 72, color: LocationLook.outline),
                              _quickAction(Icons.add_location_alt_outlined,
                                  t('Choose on map', 'मैप पर चुनें'), _openMap),
                            ]),
                          ),
                          const SizedBox(height: 24),
                        ],
                        if (!widget.pinOnly && (matches.isNotEmpty || query.isEmpty || _failed)) ...[
                          Row(children: [
                            Expanded(child: Text(t('Saved addresses', 'सेव किए गए पते'),
                                style: LocationLook.title)),
                            IconButton(
                              onPressed: _loading ? null : _load,
                              tooltip: t('Refresh addresses', 'पते रीफ़्रेश करें'),
                              icon: const Icon(Icons.refresh_rounded, color: LocationLook.muted),
                            ),
                          ]),
                          if (_loading) const LinearProgressIndicator(minHeight: 3),
                          if (_failed)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(t('Could not load saved addresses.', 'सेव किए गए पते नहीं मिले।')),
                              trailing: TextButton(onPressed: _load, child: Text(t('Retry', 'फिर कोशिश करें'))),
                            ),
                          if (!_failed && !_loading && matches.isEmpty) _empty(),
                          if (matches.isNotEmpty && !widget.forBooking)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: Text(t('Tap an address to make it your default.',
                                  'डिफ़ॉल्ट बनाने के लिए पता चुनें।'),
                                  style: const TextStyle(color: LocationLook.muted)),
                            ),
                          for (final a in matches)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: ServiceAddressCard(
                                key: ValueKey(a['id']),
                                address: a,
                                selected: widget.forBooking
                                    ? a['id'] == widget.selectedId : a['is_default'] == true,
                                busy: busy && _busyId == a['id'],
                                onTap: () => _pick(a),
                                trailing: widget.forBooking ? null : _actions(a),
                              ),
                            ),
                        ],
                        if (query.isNotEmpty)
                          AddressSuggestions(
                            query: query,
                            mapCenter: widget.mapCenter,
                            onPick: (pin) => _finish(AddressPickerResult(pin: pin)),
                            onMap: _openMap,
                          ),
                      ]),
                    )),
                  ],
                ),
              ),
            )),
          ])),
        ),
      ),
    );
  }

  Widget _quickAction(IconData icon, String title, VoidCallback action) => ListTile(
    onTap: action,
    contentPadding: const EdgeInsets.symmetric(vertical: 6, horizontal: 14),
    leading: PlaceIcon(icon),
    title: Text(title, style: const TextStyle(
      color: LocationLook.forest, fontWeight: FontWeight.w700, fontSize: 16,
    )),
    trailing: const Icon(Icons.arrow_forward_ios_rounded, size: 16, color: LocationLook.muted),
  );

  Widget _empty() {
    final t = AirwayText.tr;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 28),
      child: Column(children: [
        const PlaceIcon(Icons.bookmark_border_rounded),
        const SizedBox(height: 14),
        Text(t('No saved addresses yet', 'अभी कोई पता सेव नहीं है'),
            style: LocationLook.title, textAlign: TextAlign.center),
        const SizedBox(height: 6),
        Text(t('Choose a place on the map to save your first address.',
            'पहला पता सेव करने के लिए मैप पर जगह चुनें।'),
            style: const TextStyle(color: LocationLook.muted), textAlign: TextAlign.center),
        const SizedBox(height: 12),
        TextButton.icon(
          onPressed: _openMap, icon: const Icon(Icons.add_rounded),
          label: Text(t('Add an address', 'पता जोड़ें')),
        ),
      ]),
    );
  }
}
