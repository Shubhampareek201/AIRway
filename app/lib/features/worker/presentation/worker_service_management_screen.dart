import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:airway/features/worker/presentation/worker_ui.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/features/catalog/data/catalog_models.dart';
import 'package:airway/features/worker/data/worker_api.dart';
import 'package:airway/features/worker/data/worker_app_api.dart';
import 'package:airway/features/worker/data/worker_models.dart';
import 'package:airway/features/worker/presentation/widgets/worker_service_picker.dart';

class WorkerServiceManagementScreen extends StatefulWidget {
  final WorkerProfile profile;
  const WorkerServiceManagementScreen({super.key, required this.profile});

  @override
  State<WorkerServiceManagementScreen> createState() => _WorkerServiceManagementScreenState();
}

class _WorkerServiceManagementScreenState extends State<WorkerServiceManagementScreen> {
  List<Service> _catalogue = [];
  late final Set<int> _selected = widget.profile.serviceItems
      .map((row) => int.tryParse(row['service']?.toString() ?? ''))
      .whereType<int>()
      .toSet();
  final Map<int, Set<String>> _capabilities = {};
  final Map<int, Set<String>> _saved = {};
  bool get _dirty => !setEquals(_selected, _saved.keys.toSet()) ||
      _selected.any((id) => !setEquals(_saved[id], _capabilities[id] ?? const <String>{}));
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    for (final row in widget.profile.serviceItems) {
      final id = int.tryParse(row['service']?.toString() ?? '');
      if (id == null) continue;
      final tasks = row['capabilities'] as List? ?? const [];
      _capabilities[id] = tasks.map((value) => value.toString()).toSet();
      _saved[id] = Set.of(_capabilities[id]!);
    }
    _load();
  }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final services = await WorkerAppApi.fetchServicesForWorkerApplication();
      if (!mounted) return;
      setState(() { _catalogue = services; _loading = false; });
    } catch (e) {
      if (mounted) setState(() { _loading = false; _error = e.toString(); });
    }
  }


  Future<void> _save() async {
    if (_saving || !_dirty) return;
    FocusScope.of(context).unfocus();
    setState(() => _saving = true);
    try {
      // Keep confirmed changes if a later request fails. Retry only outstanding work.
      final remove = _saved.keys.toSet().difference(_selected);
      for (final serviceId in _selected) {
        final matches = _catalogue.where((item) => item.id == serviceId).toList();
        final service = matches.isEmpty ? null : matches.first;
        if (service == null) continue;
        final tasks = (_capabilities[serviceId] ?? <String>{}).toList()..sort();
        if (!setEquals(_saved[serviceId], tasks.toSet())) {
          await WorkerApi.addService(serviceId: serviceId, capabilities: tasks);
          _saved[serviceId] = tasks.toSet();
        }
      }
      for (final serviceId in remove) {
        await WorkerApi.removeService(serviceId);
        _saved.remove(serviceId);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AirwayText.tr('Your service list has been updated.', 'आपकी सेवा सूची अपडेट हो गई है।'))));
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AirwayText.tr('Some service changes could not be saved: $e', 'कुछ सेवा बदलाव सेव नहीं हो सके: $e'))));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final inactiveRows = widget.profile.serviceItems.where((row) {
      final id = int.tryParse(row['service']?.toString() ?? '');
      return id != null && _selected.contains(id) && !_catalogue.any((service) => service.id == id);
    }).toList();
    return WorkerEditGuard(dirty: _dirty, saving: _saving, child: WorkerPage(
      appBar: AppBar(title: Text(AirwayText.tr('My services', 'मेरी सेवाएँ'))),
      bottomNavigationBar: _loading || _error != null ? null : WorkerActionBar(
        child: FilledButton(
          onPressed: _saving || !_dirty ? null : _save,
          child: Text(_saving ? AirwayText.tr('Saving…', 'सहेज रहे हैं…')
              : AirwayText.tr('Save service changes', 'सेवा बदलाव सहेजें')),
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? WorkerRetry(title: _error!, onRetry: _load)
              : AbsorbPointer(
                  absorbing: _saving,
                  child: ListView(
                    keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
                    children: [
                      WorkerIntro(Icons.home_repair_service_outlined,
                        AirwayText.tr('Services selected · ${_selected.length}', 'चुनी गई सेवाएँ · ${_selected.length}'),
                        AirwayText.tr('Choose your services and review the skills you can offer.',
                          'सेवाएँ चुनें और अपने कौशल की समीक्षा करें।')),
                      WorkerServicePicker(
                        services: _catalogue,
                        selectedIds: _selected,
                        capabilities: _capabilities,
                        onServiceAdded: (id) => setState(() {
                          _selected.add(id);
                          _capabilities.putIfAbsent(id, () => <String>{});
                        }),
                        onServiceRemoved: (id) => setState(() {
                          _selected.remove(id);
                          _capabilities.remove(id);
                        }),
                        onCapabilityChanged: (id, task, selected) => setState(() {
                          final values = _capabilities.putIfAbsent(id, () => <String>{});
                          if (selected) { values.add(task); } else { values.remove(task); }
                        }),
                      ),
                      if (inactiveRows.isNotEmpty) ...[
                        const SizedBox(height: 20),
                        Text(AirwayText.tr('Unavailable services', 'अनुपलब्ध सेवाएँ'), style: TextStyle(fontWeight: FontWeight.w700)),
                        const SizedBox(height: 6),
                        ...inactiveRows.map((row) {
                          final id = int.tryParse(row['service']?.toString() ?? '');
                          return Card(child: ListTile(
                            leading: const Icon(Icons.info_outline, color: WorkerLook.amber),
                            title: Text(row['service_title']?.toString() ?? 'Inactive service'),
                            subtitle: Text(AirwayText.tr('This service is no longer active. Remove it from your profile if you no longer provide it.', 'यह सेवा अब सक्रिय नहीं है। यदि आप इसे नहीं देते, तो अपनी प्रोफ़ाइल से हटाएँ।')),
                            trailing: IconButton(
                              tooltip: AirwayText.tr('Remove service', 'सेवा हटाएँ'),
                              onPressed: _saving || id == null ? null : () => setState(() { _selected.remove(id); }),
                              icon: const Icon(Icons.remove_circle_outline),
                            ),
                          ));
                        }),
                      ],
                    ],
                  ),
                ),
    ));
  }
}
