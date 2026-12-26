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
    return WorkerPage(
      appBar: AppBar(title: Text(t('Working hours', 'कार्य समय'))),
      bottomNavigationBar: _loading || _error != null ? null : WorkerActionBar(
        child: FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(_saving ? t('Saving…', 'सहेज रहे हैं…') : t('Save working hours', 'कार्य समय सहेजें')),
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(_error!, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(onPressed: () {
                      setState(() { _loading = true; _error = null; });
                      _load();
                    }, icon: const Icon(Icons.refresh), label: Text(t('Try again', 'फिर कोशिश करें'))),
                  ]),
                ))
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    WorkerIntro(Icons.calendar_month_outlined,
                      t('Working days · ${_hours.length} of 7', 'काम के दिन · 7 में से ${_hours.length}'),
                      t('Go online during your approved hours to receive new requests. Accepted jobs stay on your schedule.',
                          'नई रिक्वेस्ट के लिए तय समय में ऑनलाइन रहें। स्वीकार किए गए काम आपके शेड्यूल में रहेंगे।')),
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
    );
  }
}
