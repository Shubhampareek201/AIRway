import 'package:flutter/material.dart';
import 'package:airway/features/worker/presentation/worker_ui.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/features/catalog/data/catalog_models.dart';

class WorkerServicePicker extends StatefulWidget {
  final List<Service> services;
  final Set<int> selectedIds;
  final Map<int, Set<String>> capabilities;
  final ValueChanged<int> onServiceAdded;
  final ValueChanged<int> onServiceRemoved;
  final void Function(int, String, bool) onCapabilityChanged;
  final String? errorText;
  const WorkerServicePicker({super.key, required this.services, required this.selectedIds, required this.capabilities, required this.onServiceAdded, required this.onServiceRemoved, required this.onCapabilityChanged, this.errorText});
  @override
  State<WorkerServicePicker> createState() => _WorkerServicePickerState();
}

class _WorkerServicePickerState extends State<WorkerServicePicker> {
  int _step = 0;
  String? _root;
  int? _skillServiceId;
  String _audience = 'all';
  String _query = '';
  bool _selectedOnly = false;
  final Set<String> _expanded = {};

  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _chooseCategory(String root) {
    _search.clear();
    setState(() {
      _root = root;
      _step = 1;
      _query = '';
      _selectedOnly = false;
      _audience = 'all';
      _expanded.clear();
    });
  }

  String _rootName(Service s) => s.categoryRootName.trim().isEmpty ? s.categoryName : s.categoryRootName;
  List<String> get _roots => widget.services.map(_rootName).toSet().toList()..sort();
  List<Service> get _rootServices => widget.services.where((s) => _rootName(s) == _root).toList();
  bool get _isBeauty => _rootServices.any((s) => s.categoryRootSlug == 'beauty');

  List<Service> get _visible {
    final q = _query.trim().toLowerCase();
    return _rootServices.where((s) {
      if (_selectedOnly && !widget.selectedIds.contains(s.id)) return false;
      final audienceOk = !_isBeauty || _audience == 'all' || s.audience.toLowerCase() == _audience;
      return audienceOk && (q.isEmpty || s.title.toLowerCase().contains(q) || s.categoryName.toLowerCase().contains(q));
    }).toList();
  }

  Map<String, List<Service>> get _groups {
    final map = <String, List<Service>>{};
    for (final s in _visible) {
      final name = s.categoryName.trim().isEmpty ? 'Other services' : s.categoryName.trim();
      map.putIfAbsent(name, () => []).add(s);
    }
    return map;
  }

  int _count(Iterable<Service> list) => list.where((s) => widget.selectedIds.contains(s.id)).length;

  void _select(Iterable<Service> list, bool value) {
    for (final s in list) {
      final has = widget.selectedIds.contains(s.id);
      if (value && !has) widget.onServiceAdded(s.id);
      if (!value && has) widget.onServiceRemoved(s.id);
    }
    setState(() {});
  }

  Widget _allTile(String title, List<Service> list) {
    final count = _count(list);
    final all = list.isNotEmpty && count == list.length;
    return CheckboxListTile(
      dense: true, contentPadding: EdgeInsets.zero, tristate: true,
      value: all ? true : count == 0 ? false : null,
      controlAffinity: ListTileControlAffinity.leading,
      title: Text(title, style: WorkerLook.title),
      secondary: WorkerTag('$count / ${list.length}'),
      onChanged: list.isEmpty ? null : (_) => _select(list, !all),
    );
  }

  List<String> _tasks(Service s) => <String>{
    ...s.variants.expand((v) => v.includedTasks),
    ...s.addons.map((a) => a.title),
  }.map((v) => v.trim()).where((v) => v.isNotEmpty).toList()..sort();

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final selected = widget.services.where((s) => widget.selectedIds.contains(s.id)).toList();
    final current = selected.isEmpty ? null
        : selected.firstWhere((s) => s.id == _skillServiceId, orElse: () => selected.first);
    final titles = [t('Category', 'श्रेणी'), t('Services', 'सेवाएँ'), t('Skills', 'कौशल')];
    final groups = _groups;
    final filtered = _selectedOnly || _query.trim().isNotEmpty || _audience != 'all';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      WorkerFilters(
        labels: titles, selected: _step,
        enabled: (i) => i == 0 || (i == 1 && _root != null) || (i == 2 && current != null),
        onChange: (i) {
          FocusScope.of(context).unfocus();
          setState(() => _step = i);
        },
      ),
      const SizedBox(height: 10),
      if (widget.errorText != null)
        Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(widget.errorText!,
          style: const TextStyle(color: AirwayColors.error, fontSize: 12))),
      if (_step == 0) ...[
        Text(t('Choose a category to see individual services.', 'सेवाएँ देखने के लिए श्रेणी चुनें।'), style: WorkerLook.small),
        const SizedBox(height: 10),
        for (final root in _roots)
          _category(root, widget.services.where((s) => _rootName(s) == root).toList()),
      ] else if (_step == 1) ...[
        Row(children: [
          IconButton(
            tooltip: t('Categories', 'श्रेणियाँ'),
            icon: const Icon(Icons.arrow_back_rounded, size: 20),
            onPressed: () => setState(() => _step = 0),
          ),
          Expanded(child: Text(_root ?? titles[1], style: WorkerLook.title)),
          WorkerTag(t('${selected.length} selected', '${selected.length} चुनी गईं')),
        ]),
        TextField(
          controller: _search,
          onChanged: (v) => setState(() => _query = v),
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search_rounded),
            hintText: t('Find a service', 'सेवा खोजें'),
            suffixIcon: _query.isEmpty ? null : IconButton(
              tooltip: t('Clear', 'हटाएँ'), icon: const Icon(Icons.close_rounded),
              onPressed: () {
                _search.clear();
                setState(() => _query = '');
              },
            ),
          ),
        ),
        const SizedBox(height: 6),
        Align(alignment: Alignment.centerLeft, child: FilterChip(
          selected: _selectedOnly,
          label: Text(t('Selected only (${_count(_rootServices)})', 'केवल चुनी गई (${_count(_rootServices)})')),
          onSelected: (value) => setState(() => _selectedOnly = value),
        )),
        if (_isBeauty) ...[
          const SizedBox(height: 8),
          Wrap(spacing: 5, children: [
            for (final item in {
              'all': t('All', 'सभी'), 'women': t('Women', 'महिला'),
              'men': t('Men', 'पुरुष'), 'unisex': t('Unisex', 'सभी के लिए'),
            }.entries)
              ChoiceChip(
                label: Text(item.value), selected: _audience == item.key, showCheckmark: false,
                onSelected: (_) => setState(() => _audience = item.key),
              ),
          ]),
        ],
        if (groups.isEmpty) ...[
          const SizedBox(height: 16),
          WorkerIntro(Icons.search_off_rounded, t('No matching services', 'कोई सेवा नहीं मिली'),
              t('Try another name or filter.', 'दूसरा नाम या फ़िल्टर आज़माएँ।')),
          if (filtered) TextButton(
            onPressed: () => _chooseCategory(_root!),
            child: Text(t('Clear filters', 'फ़िल्टर हटाएँ')),
          ),
        ] else ...[
          if (!_selectedOnly)
            _allTile(filtered ? t('Select all results', 'सभी नतीजे चुनें')
                : t('Select this category', 'पूरी श्रेणी चुनें'), _visible),
          for (final group in groups.entries) _group(group.key, group.value),
        ],
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: current == null ? null : () => setState(() => _step = 2),
          icon: const Icon(Icons.checklist_rounded),
          label: Text(t('Review skills', 'कौशल देखें')),
        ),
      ] else if (current != null) ...[
        Text(t('Select only the work you are trained for. Changes may need approval.',
            'सिर्फ़ वही काम चुनें जिनका प्रशिक्षण मिला है। बदलाव के लिए मंज़ूरी लग सकती है।'), style: WorkerLook.small),
        const SizedBox(height: 14),
        DropdownButtonFormField<int>(
          key: ValueKey(current.id), isExpanded: true, initialValue: current.id,
          decoration: InputDecoration(labelText: t('Service', 'सेवा')),
          items: selected.map((s) => DropdownMenuItem(
            value: s.id, child: Text(s.title, overflow: TextOverflow.ellipsis),
          )).toList(),
          onChanged: (id) => setState(() => _skillServiceId = id),
        ),
        const SizedBox(height: 12),
        _skills(current),
        OutlinedButton.icon(
          onPressed: () => setState(() => _step = 0), icon: const Icon(Icons.add),
          label: Text(t('Add or change services', 'सेवाएँ जोड़ें या बदलें')),
        ),
      ] else
        Text(t('Select at least one service.', 'कम से कम एक सेवा चुनें।')),
    ]);
  }

  Widget _category(String root, List<Service> list) {
    final count = _count(list);
    final t = AirwayText.tr;
    return Card(child: Column(children: [
      ListTile(
        leading: WorkerIcon(count == 0 ? Icons.grid_view_rounded : Icons.check_circle_outline),
        title: Text(root),
        subtitle: Text(t('$count of ${list.length} selected', '${list.length} में से $count चुनी गईं')),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () => _chooseCategory(root),
      ),
      const Divider(height: 1),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 12),
        child: _allTile(t('Select all', 'सभी चुनें'), list)),
    ]));
  }

  Widget _group(String name, List<Service> list) {
    final expanded = _query.trim().isNotEmpty || _expanded.contains(name);
    final t = AirwayText.tr;
    return Card(child: Column(children: [
      ListTile(
        title: Text(name),
        subtitle: Text('${_count(list)} / ${list.length}'),
        trailing: _query.trim().isNotEmpty ? null
            : Icon(expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded),
        onTap: _query.trim().isNotEmpty ? null : () => setState(() {
          if (!_expanded.remove(name)) _expanded.add(name);
        }),
      ),
      if (expanded) ...[
        const Divider(height: 1),
        if (list.length > 1)
          Padding(padding: const EdgeInsets.symmetric(horizontal: 12),
            child: _allTile(t('Select group', 'पूरा समूह चुनें'), list)),
        for (final service in list)
          CheckboxListTile(
            dense: true, controlAffinity: ListTileControlAffinity.leading,
            value: widget.selectedIds.contains(service.id), title: Text(service.title),
            onChanged: (value) {
              if (value == true) {
                widget.onServiceAdded(service.id);
                setState(() => _skillServiceId = service.id);
              } else {
                widget.onServiceRemoved(service.id);
              }
            },
          ),
      ],
    ]));
  }

  Widget _skills(Service service) {
    final tasks = _tasks(service);
    final chosen = widget.capabilities[service.id] ?? const <String>{};
    final t = AirwayText.tr;
    if (tasks.isEmpty) {
      return Padding(padding: const EdgeInsets.only(bottom: 16), child: Text(
        t('No additional skills to select for this service.', 'इस सेवा के लिए अलग से कौशल चुनने की ज़रूरत नहीं है।'),
        style: WorkerLook.small,
      ));
    }
    return Card(child: Column(children: [
      ListTile(title: Text(t('Skills selected', 'चुने हुए कौशल')),
          trailing: WorkerTag('${tasks.where(chosen.contains).length} / ${tasks.length}')),
      for (final task in tasks)
        CheckboxListTile(
          value: chosen.contains(task), title: Text(task), dense: true,
          onChanged: (value) => widget.onCapabilityChanged(service.id, task, value == true),
        ),
    ]));
  }
}