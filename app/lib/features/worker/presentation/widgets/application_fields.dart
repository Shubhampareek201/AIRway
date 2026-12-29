import 'package:flutter/material.dart';

import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/core/widgets/customer_ui.dart';
import 'package:airway/features/catalog/data/catalog_models.dart';

class ApplicationProgress extends StatelessWidget {
  const ApplicationProgress({
    super.key, required this.index, required this.count, required this.icon,
    required this.title, required this.hint, required this.resume, required this.editing,
  });
  final int index, count;
  final IconData icon;
  final String title, hint;
  final bool resume, editing;

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final step = index + 1;
    final caption = resume ? t('Saved application', 'सेव किया आवेदन')
        : editing ? t('Edit details', 'जानकारी बदलें')
        : t('Step $step of $count', 'चरण $step / $count');
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
      decoration: const BoxDecoration(color: Colors.white, border: Border(bottom: BorderSide(color: CustomerUi.line))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (!resume && !editing) ...[
          ExcludeSemantics(child: Row(children: [
            for (var i = 0; i < count; i++) ...[
              if (i > 0) const SizedBox(width: 5),
              Expanded(child: AnimatedContainer(
                duration: CustomerUi.motion(context, 220), height: 4,
                decoration: BoxDecoration(borderRadius: BorderRadius.circular(6),
                  color: i <= index ? CustomerUi.accent : CustomerUi.line),
              )),
            ],
          ])),
          const SizedBox(height: 13),
        ],
        Row(children: [
          AnimatedSwitcher(duration: CustomerUi.motion(context),
              child: CustomerIcon(icon, key: ValueKey(icon))),
          const SizedBox(width: 11),
          Expanded(child: Semantics(header: true, liveRegion: true,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(caption, style: CustomerUi.action),
              Text(title, style: CustomerUi.page),
            ]),
          )),
        ]),
        const SizedBox(height: 7),
        Text(hint, style: CustomerUi.detail),
      ]),
    );
  }
}

class ApplicationNote extends StatelessWidget {
  const ApplicationNote(this.message, {super.key, this.warning = false});
  final String message;
  final bool warning;

  @override
  Widget build(BuildContext context) => Semantics(liveRegion: true, child: Container(
    padding: const EdgeInsets.all(13), margin: const EdgeInsets.only(bottom: 12),
    decoration: BoxDecoration(color: warning ? AirwayColors.warningSoft : CustomerUi.wash,
        borderRadius: BorderRadius.circular(14)),
    child: Row(children: [
      Icon(Icons.info_outline_rounded, color: warning ? CustomerUi.amber : CustomerUi.accent, size: 19),
      const SizedBox(width: 9),
      Expanded(child: Text(message, style: CustomerUi.detail.copyWith(color: CustomerUi.ink))),
    ]),
  ));
}

class ApplicationWait extends StatelessWidget {
  const ApplicationWait({super.key, required this.label});
  final String label;

  @override
  Widget build(BuildContext context) => Center(child: SingleChildScrollView(
    padding: const EdgeInsets.all(24),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      const SizedBox.square(dimension: 26, child: CircularProgressIndicator(strokeWidth: 2.5, color: CustomerUi.accent)),
      const SizedBox(height: 14),
      Semantics(liveRegion: true, child: Text(label, textAlign: TextAlign.center, style: CustomerUi.title)),
    ]),
  ));
}

class ApplicationSearch extends StatelessWidget {
  const ApplicationSearch({super.key, required this.controller, required this.hint, required this.onChange});
  final TextEditingController controller;
  final String hint;
  final VoidCallback onChange;

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller, onChanged: (_) => onChange(),
    textInputAction: TextInputAction.search, style: CustomerUi.title,
    decoration: InputDecoration(
      prefixIcon: const Icon(Icons.search_rounded, size: 21), hintText: hint,
      hintStyle: CustomerUi.detail.copyWith(fontSize: 13),
      suffixIcon: controller.text.isEmpty ? null : IconButton(
        tooltip: AirwayText.tr('Clear search', 'खोज हटाएँ'), icon: const Icon(Icons.close_rounded, size: 19),
        onPressed: () { controller.clear(); onChange(); },
      ),
    ),
  );
}

/// The application has its own step navigation. Keep category, service and
/// skill choices together instead of nesting another stepper inside it.
class ApplicationServices extends StatefulWidget {
  const ApplicationServices({
    super.key, required this.services, required this.selected, required this.skills,
    required this.onSelect, required this.onSkills, this.error,
  });
  final List<Service> services;
  final Set<int> selected;
  final Map<int, Set<String>> skills;
  final void Function(List<Service>, bool) onSelect;
  final void Function(int, Set<String>) onSkills;
  final String? error;

  @override
  State<ApplicationServices> createState() => _ApplicationServicesState();
}

class _ApplicationServicesState extends State<ApplicationServices> {
  final _search = TextEditingController();
  final _expanded = <(String, String)>{};
  String? _root, _audience;
  bool _selectedOnly = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  String _category(Service service) => service.categoryRootName.trim().isNotEmpty
      ? service.categoryRootName : service.categoryName;

  List<String> _tasks(Service service) => {
    ...service.variants.expand((v) => v.includedTasks),
    ...service.addons.map((item) => item.title),
  }.map((s) => s.trim()).where((s) => s.isNotEmpty && s.length <= 150).toSet().toList()..sort();

  void _reset() {
    _search.clear();
    _root = null;
    _audience = null;
    _selectedOnly = false;
  }

  Future<void> _chooseSkills(Service service, List<String> tasks) async {
    FocusScope.of(context).unfocus();
    final t = AirwayText.tr;
    final draft = <String>{...?widget.skills[service.id]};
    final chosen = await showModalBottomSheet<Set<String>>(
      context: context, useSafeArea: true, showDragHandle: true, isScrollControlled: true,
      backgroundColor: Colors.white, constraints: const BoxConstraints(maxWidth: 600),
      builder: (sheet) => SafeArea(top: false, child: StatefulBuilder(builder: (context, update) =>
        SingleChildScrollView(padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(service.title, style: CustomerUi.page),
            const SizedBox(height: 5),
            Text(t('Choose the tasks you can perform. Skills are optional.',
                'जो काम आप कर सकते हैं उन्हें चुनें। कौशल चुनना वैकल्पिक है।'), style: CustomerUi.detail),
            if (draft.length >= 100) Text(t('Up to 100 skills per service.', 'हर सेवा के लिए अधिकतम 100 कौशल।'),
                style: CustomerUi.action),
            for (final task in tasks)
              CheckboxListTile(
                dense: true, contentPadding: EdgeInsets.zero,
                value: draft.contains(task), title: Text(task, style: CustomerUi.title),
                onChanged: draft.length >= 100 && !draft.contains(task) ? null : (v) => update(() {
                  if (v == true) {
                    draft.add(task);
                  } else {
                    draft.remove(task);
                  }
                }),
              ),
            const SizedBox(height: 8),
            FilledButton(style: CustomerUi.primary, onPressed: () => Navigator.pop(sheet, draft),
                child: Text(t('Save skills · ${draft.length}', 'कौशल सेव करें · ${draft.length}'))),
            TextButton(onPressed: () => Navigator.pop(sheet), child: Text(t('Cancel', 'रद्द करें'))),
          ]),
        ),
      )),
    );
    if (mounted && chosen != null && widget.selected.contains(service.id)) widget.onSkills(service.id, chosen);
  }

  int _count(List<Service> services) => services.where((s) => widget.selected.contains(s.id)).length;

  Widget _bulk(List<Service> services, String label) {
    final count = _count(services);
    final all = count == services.length;
    return CheckboxListTile(
      tristate: true, dense: true, contentPadding: EdgeInsets.zero,
      value: all ? true : count == 0 ? false : null, controlAffinity: ListTileControlAffinity.leading,
      title: Text('$label · $count / ${services.length}', style: CustomerUi.action),
      onChanged: (_) => widget.onSelect(services, !all),
    );
  }

  Widget _service(Service service) {
    final t = AirwayText.tr;
    final selected = widget.selected.contains(service.id);
    final tasks = selected ? _tasks(service) : <String>[];
    final count = widget.skills[service.id]?.length ?? 0;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      CheckboxListTile(
        contentPadding: EdgeInsets.zero, value: selected, dense: true,
        controlAffinity: ListTileControlAffinity.leading,
        title: Text(service.title, style: CustomerUi.title.copyWith(
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? CustomerUi.accent : CustomerUi.ink)),
        onChanged: (value) => widget.onSelect([service], value == true),
      ),
      if (tasks.isNotEmpty) Padding(padding: const EdgeInsets.only(left: 34),
        child: TextButton.icon(
          onPressed: () => _chooseSkills(service, tasks),
          icon: Icon(count > 0 ? Icons.check_circle_outline_rounded : Icons.add_rounded, size: 17),
          label: Text(count == 0 ? t('Add skills', 'कौशल जोड़ें')
              : t('Edit skills · $count', 'कौशल बदलें · $count')),
        )),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final query = _search.text.trim().toLowerCase();
    final roots = widget.services.map(_category).toSet().toList()..sort();
    final matches = widget.services.where((s) {
      if (_root != null && _category(s) != _root) return false;
      if (_selectedOnly && !widget.selected.contains(s.id)) return false;
      if (_audience != null && s.audience.toLowerCase() != _audience) return false;
      return query.isEmpty || [s.title, _category(s), s.categoryName]
          .any((label) => label.toLowerCase().contains(query));
    }).toList();
    final beauty = widget.services.any((s) => _category(s) == _root && s.categoryRootSlug == 'beauty');
    final groups = <(String, String), List<Service>>{};
    for (final service in matches) {
      final key = (_category(service), service.categoryName);
      groups.putIfAbsent(key, () => []).add(service);
    }
    final count = widget.selected.length;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ApplicationSearch(controller: _search, hint: t('Search services or categories', 'सेवा या श्रेणी खोजें'),
          onChange: () => setState(() {})),
      const SizedBox(height: 8),
      SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(children: [
        for (final root in <String?>[null, ...roots])
          Padding(padding: const EdgeInsets.only(right: 7), child: ChoiceChip(
            showCheckmark: false, selected: _root == root,
            label: Text(root ?? t('All categories', 'सभी श्रेणियाँ')),
            onSelected: (_) => setState(() { _root = root; _audience = null; }),
          )),
      ])),
      if (beauty)
        Wrap(spacing: 6, children: [
          for (final item in {'women': t('Women', 'महिला'), 'men': t('Men', 'पुरुष'),
              'unisex': t('Unisex', 'सभी के लिए')}.entries)
            FilterChip(selected: _audience == item.key, label: Text(item.value),
              onSelected: (v) => setState(() => _audience = v ? item.key : null)),
        ]),
      Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Text(t('$count selected', '$count चुनी गईं'), style: CustomerUi.title),
        FilterChip(label: Text(t('Selected only', 'केवल चुनी गईं')), selected: _selectedOnly,
          onSelected: (value) => setState(() { _reset(); _selectedOnly = value; })),
      ]),
      if (widget.error != null)
        Padding(padding: const EdgeInsets.only(bottom: 8), child: Semantics(liveRegion: true,
          child: Text(widget.error!, style: CustomerUi.detail.copyWith(color: AirwayColors.error)))),
      if (matches.isEmpty)
        CustomerPanel(child: Column(children: [
          Text(t('No services in this view.', 'इस सूची में कोई सेवा नहीं है।'), style: CustomerUi.detail),
          TextButton(onPressed: () => setState(_reset), child: Text(t('Show all services', 'सभी सेवाएँ दिखाएँ'))),
        ])),
      if (_root != null && groups.length > 1 && !_selectedOnly)
        _bulk(matches, t('Select visible services', 'दिख रही सेवाएँ चुनें')),
      for (final entry in groups.entries)
        _group(entry.key, entry.value, query.isNotEmpty || _selectedOnly || groups.length == 1),
    ]);
  }

  Widget _group((String, String) name, List<Service> services, bool showAll) {
    final t = AirwayText.tr;
    final open = showAll || _expanded.contains(name);
    final label = {if (_root == null && name.$1.isNotEmpty) name.$1,
      if (name.$2.isNotEmpty) name.$2}.join(' · ');
    final count = _count(services);
    return Padding(padding: const EdgeInsets.only(top: 8),
      child: CustomerPanel(padding: EdgeInsets.zero, child: Column(children: [
        ListTile(
          title: Text(label.isEmpty ? name.$1 : label, style: CustomerUi.title),
          subtitle: Text(t('$count of ${services.length} selected', '${services.length} में से $count चुनी गईं'),
              style: count > 0 ? CustomerUi.action : CustomerUi.detail),
          trailing: showAll ? null : AnimatedRotation(turns: open ? .5 : 0, duration: CustomerUi.motion(context),
              child: const Icon(Icons.keyboard_arrow_down_rounded)),
          onTap: showAll ? null : () => setState(() {
            if (!_expanded.remove(name)) _expanded.add(name);
          }),
        ),
        AnimatedSize(duration: CustomerUi.motion(context, 200), curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: open ? Padding(padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Divider(height: 1),
              if (services.length > 1 && !_selectedOnly) _bulk(services, t('Select group', 'समूह चुनें')),
              for (final service in services) _service(service),
            ]),
          ) : const SizedBox(width: double.infinity)),
      ])),
    );
  }
}
