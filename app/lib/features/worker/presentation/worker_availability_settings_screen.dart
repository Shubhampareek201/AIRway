import 'package:flutter/material.dart';
import 'package:airway/features/worker/presentation/worker_ui.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/features/worker/data/worker_api.dart';

class WorkerAvailabilitySettingsScreen extends StatefulWidget {
  const WorkerAvailabilitySettingsScreen({super.key});

  @override
  State<WorkerAvailabilitySettingsScreen> createState() =>
      _WorkerAvailabilitySettingsScreenState();
}

class _WorkerAvailabilitySettingsScreenState
    extends State<WorkerAvailabilitySettingsScreen> {
  final Map<int, Map<String, String>> _hours = {};
  bool _loading = true;
  bool _saving = false;
  String? _error;
  String _initial = '';
  String get _snapshot => (_hours.keys.toList()..sort())
      .map((d) => "$d-${_hours[d]!['start']}-${_hours[d]!['end']}").join('|');
  bool get _dirty => _initial != _snapshot;

  Future<void> _copyHours(int day) async {
    final t = AirwayText.tr;
    final slot = _hours[day]!;
    final hours = "${_displayTime(slot['start']!)} – ${_displayTime(slot['end']!)}";
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        scrollable: true,
        title: Text(t('Copy working hours?', 'कार्य समय कॉपी करें?')),
        content: Text(t('Use $hours on all ${_hours.length} selected days? Your days off will stay the same.',
            'सभी ${_hours.length} चुने हुए दिनों में $hours रखें? छुट्टी के दिन नहीं बदलेंगे।')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog), child: Text(t('Cancel', 'रद्द करें'))),
          FilledButton(onPressed: () => Navigator.pop(dialog, true), child: Text(t('Apply', 'लागू करें'))),
        ],
      ),
    );
    if (mounted && confirm == true) setState(() => _hours.updateAll((_, _) => Map.of(slot)));
  }


  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final rows = await WorkerApi.getWorkerSchedules();
      if (!mounted) return;
      setState(() {
        _hours.clear();
        for (final row in rows) {
          if (row['is_active'] == false) continue;
          final day = int.tryParse(row['weekday']?.toString() ?? '');
          if (day == null || day < 0 || day > 6) continue;
          _hours[day] = {
            'start': (row['start_time']?.toString() ?? '09:00').substring(0, 5),
            'end': (row['end_time']?.toString() ?? '18:00').substring(0, 5),
          };
        }
        _initial = _snapshot;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _pickTime(int day, String key) async {
    final current = _hours[day]![key]!;
    final parts = current.split(':');
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: int.parse(parts[0]), minute: int.parse(parts[1])),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _hours[day]![key] =
          '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
    });
  }

  String _displayTime(String value) {
    final parts = value.split(':');
    return TimeOfDay(hour: int.parse(parts[0]), minute: int.parse(parts[1]))
        .format(context);
  }

  Future<void> _save() async {
    if (_saving || !_dirty) return;
    if (_hours.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Select at least one working day.', 'कम से कम एक दिन चुनें।'))),
      );
      return;
    }
    for (final entry in _hours.entries) {
      if (entry.value['start']!.compareTo(entry.value['end']!) >= 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${WorkerWeek.weekday(entry.key)} · ${AirwayText.tr('End time must be after start time.', 'समाप्ति समय शुरू होने के बाद होना चाहिए।')}')),
        );
        return;
      }
    }
    setState(() => _saving = true);
    try {
      final rows = _hours.entries.map((entry) => {
        'weekday': entry.key,
        'start_time': entry.value['start'],
        'end_time': entry.value['end'],
        'is_active': true,
      }).toList()..sort((a, b) => (a['weekday'] as int).compareTo(b['weekday'] as int));
      final saved = await WorkerApi.updateWorkerSchedules(rows);
      if (!mounted) return;
      setState(() {
        _hours.clear();
        for (final row in saved) {
          final day = int.tryParse(row['weekday']?.toString() ?? '');
          if (day == null || day < 0 || day > 6 || row['is_active'] == false) continue;
          _hours[day] = {
            'start': row['start_time'].toString().substring(0, 5),
            'end': row['end_time'].toString().substring(0, 5),
          };
        }
        _initial = _snapshot;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AirwayText.tr('Working hours updated.', 'कार्य समय अपडेट हो गया।'))),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(
            AirwayText.tr('Could not update working hours: $e', 'कार्य समय अपडेट नहीं हो सका: $e'),
          )),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    final first = (_hours.keys.toList()..sort()).firstOrNull;
    return WorkerEditGuard(dirty: _dirty, saving: _saving, child: WorkerPage(
      appBar: AppBar(title: Text(t('Working hours', 'कार्य समय'))),
      bottomNavigationBar: _loading || _error != null ? null : WorkerActionBar(
        child: FilledButton(
          onPressed: _saving || !_dirty || _hours.isEmpty ? null : _save,
          child: Text(_saving ? t('Saving…', 'सहेज रहे हैं…') : t('Save working hours', 'कार्य समय सहेजें')),
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? WorkerRetry(title: _error!, onRetry: () {
                  setState(() { _loading = true; _error = null; });
                  _load();
                })
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    WorkerIntro(Icons.calendar_month_outlined,
                      t('Working days · ${_hours.length} of 7', 'काम के दिन · 7 में से ${_hours.length}'),
                      t('Go online during your approved hours to receive new requests. Accepted jobs stay on your schedule.',
                          'नई रिक्वेस्ट के लिए तय समय में ऑनलाइन रहें। स्वीकार किए गए काम आपके शेड्यूल में रहेंगे।')),
                    WorkerProgress(_hours.length / 7, label: t('Working days', 'काम के दिन')),
                    const SizedBox(height: 8),
                    if (first == null)
                      WorkerInfo(Icons.info_outline, t('Select at least one working day.', 'कम से कम एक दिन चुनें।'))
                    else if (_hours.length > 1 && _hours[first]!['start']!.compareTo(_hours[first]!['end']!) < 0)
                      Align(alignment: Alignment.centerLeft, child: TextButton.icon(
                        icon: const Icon(Icons.copy_all_rounded),
                        label: Text(t('Copy ${WorkerWeek.weekday(first)} hours to selected days',
                            'चुने हुए दिनों पर ${WorkerWeek.weekday(first)} का समय लगाएँ')),
                        onPressed: _saving ? null : () => _copyHours(first),
                      )),
                    const SizedBox(height: 8),
                    WorkerWeek(
                      hours: _hours, format: _displayTime, onTime: _pickTime, saving: _saving,
                      onToggle: (day, selected) => setState(() {
                        if (selected) {
                          _hours[day] = {'start': '09:00', 'end': '18:00'};
                        } else {
                          _hours.remove(day);
                        }
                      }),
                    ),
                  ],
                ),
    ));
  }
}
