import 'package:flutter/material.dart';
import 'package:airway/features/worker/presentation/worker_ui.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:intl/intl.dart';

import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/features/worker/data/worker_api.dart';

class WorkerLeaveScreen extends StatefulWidget {
  const WorkerLeaveScreen({super.key});

  @override
  State<WorkerLeaveScreen> createState() => _WorkerLeaveScreenState();
}

class _WorkerLeaveScreenState extends State<WorkerLeaveScreen> {
  final _reasonController = TextEditingController();
  List<Map<String, dynamic>> _leaves = [];
  DateTime? _startAt;
  DateTime? _endAt;
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _reasonController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final rows = await WorkerApi.getLeaves();
      if (!mounted) return;
      setState(() {
        _leaves = rows;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  Future<DateTime?> _chooseDate(DateTime? current, {required bool start}) async {
    final now = DateTime.now();
    final initial = current ?? now.add(const Duration(days: 1));
    final firstDate = DateTime(now.year, now.month, now.day);
    final lastDate = start
        ? DateTime(now.year + 2)
        : (_startAt ?? now).add(const Duration(days: 90));
    final boundedInitial = initial.isBefore(firstDate)
        ? firstDate
        : initial.isAfter(lastDate)
            ? lastDate
            : initial;
    final date = await showDatePicker(
      context: context,
      initialDate: boundedInitial,
      firstDate: firstDate,
      lastDate: lastDate,
    );
    if (date == null || !mounted) return null;
    final oldTime = current ?? DateTime(date.year, date.month, date.day, start ? 9 : 18);
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(oldTime),
    );
    if (time == null) return null;
    return DateTime(date.year, date.month, date.day, time.hour, time.minute);
  }

  Future<void> _submit() async {
    final start = _startAt;
    final end = _endAt;
    if (start == null || end == null || !end.isAfter(start)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Choose a valid leave start and end time.')),
      );
      return;
    }
    if (end.difference(start) > const Duration(days: 90)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('A leave request cannot exceed 90 days.')),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      await WorkerApi.requestLeave(
        startAt: start,
        endAt: end,
        reason: _reasonController.text.trim(),
      );
      _reasonController.clear();
      setState(() {
        _startAt = null;
        _endAt = null;
      });
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Leave request sent for Admin review.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AirwayText.tr('Could not submit leave request: $e', 'छुट्टी का अनुरोध नहीं भेजा जा सका: $e'))),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _cancel(Map<String, dynamic> leave) async {
    final id = int.tryParse(leave['id'].toString());
    if (id == null) return;
    try {
      await WorkerApi.cancelLeave(id);
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AirwayText.tr('Could not cancel leave: $e', 'छुट्टी रद्द नहीं हो सकी: $e'))),
        );
      }
    }
  }

  String _date(DateTime? value) =>
      value == null ? AirwayText.tr('Select date and time', 'तारीख और समय चुनें') : DateFormat('dd MMM yyyy, hh:mm a').format(value);

  Color _statusColor(String status) => switch (status) {
    'approved' => WorkerLook.green,
    'rejected' => AirwayColors.error,
    'cancelled' || 'expired' => WorkerLook.muted,
    _ => WorkerLook.amber,
  };

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    return WorkerPage(
      appBar: AppBar(title: Text(AirwayText.tr('Leave management', 'छुट्टी प्रबंधन'))),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                children: [
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          WorkerIntro(Icons.event_busy_outlined, t('Request time off', 'छुट्टी का अनुरोध'),
                            t('Resolve assigned jobs before admin approval. You won’t receive new jobs during approved leave.',
                              'एडमिन की मंज़ूरी से पहले मिले हुए काम पूरे करें। मंज़ूर छुट्टी में नए काम नहीं मिलेंगे।')),
                          OutlinedButton.icon(
                            onPressed: _saving ? null : () async {
                              final value = await _chooseDate(_startAt, start: true);
                              if (value != null && mounted) setState(() {
                                _startAt = value;
                                if (_endAt != null && !_endAt!.isAfter(value)) _endAt = null;
                              });
                            },
                            icon: const Icon(Icons.event_available_outlined),
                            label: Text('${t('From', 'से')} · ${_date(_startAt)}'),
                          ),
                          const SizedBox(height: 10),
                          OutlinedButton.icon(
                            onPressed: _saving ? null : () async {
                              final value = await _chooseDate(_endAt, start: false);
                              if (value != null && mounted) setState(() => _endAt = value);
                            },
                            icon: const Icon(Icons.event_busy_outlined),
                            label: Text('${t('Until', 'तक')} · ${_date(_endAt)}'),
                          ),
                          const SizedBox(height: 14),
                          TextField(
                            controller: _reasonController,
                            maxLines: 2,
                            maxLength: 500,
                            decoration: InputDecoration(
                              labelText: AirwayText.tr('Reason (optional)', 'कारण (वैकल्पिक)'),
                            ),
                          ),
                          const SizedBox(height: 8),
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton(
                              onPressed: _saving ? null : _submit,
                              child: _saving
                                  ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
                                  : Text(AirwayText.tr('Submit leave request', 'छुट्टी का अनुरोध भेजें')),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(t('Your requests', 'आपके अनुरोध'), style: WorkerLook.heading),
                  const SizedBox(height: 10),
                  if (_error != null) Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(_error!, style: const TextStyle(color: AirwayColors.error)),
                  ),
                  if (_leaves.isEmpty && _error == null)
                    WorkerInfo(Icons.history_outlined, t('No leave requests yet.', 'अभी कोई छुट्टी अनुरोध नहीं है।')),
                  ..._leaves.map((leave) {
                    final status = leave['status']?.toString() ?? 'pending';
                    final start = DateTime.tryParse(leave['start_at']?.toString() ?? '')?.toLocal();
                    final end = DateTime.tryParse(leave['end_at']?.toString() ?? '')?.toLocal();
                    final canCancel = status == 'pending' ||
                        (status == 'approved' && start != null && start.isAfter(DateTime.now()));
                    final history = (leave['history'] as List?)?.whereType<Map>().toList() ?? [];
                    return Card(
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            WorkerTag(switch (status) {
                              'pending' => t('Pending', 'लंबित'),
                              'approved' => t('Approved', 'स्वीकृत'),
                              'rejected' => t('Rejected', 'अस्वीकृत'),
                              'cancelled' => t('Cancelled', 'रद्द'),
                              'expired' => t('Expired', 'समाप्त'),
                              _ => status,
                            }, color: _statusColor(status)),
                            const SizedBox(height: 8),
                            WorkerInfo(Icons.calendar_today_outlined, '${_date(start)} – ${_date(end)}'),
                            if ((leave['reason'] ?? '').toString().isNotEmpty) Text(AirwayText.tr('Reason: ${leave['reason']}', 'कारण: ${leave['reason']}')),
                            if ((leave['admin_note'] ?? '').toString().isNotEmpty) Text(AirwayText.tr('Admin note: ${leave['admin_note']}', 'एडमिन नोट: ${leave['admin_note']}')),
                            for (final item in history)
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Text(
                                  '${item['to_status']}: ${item['note'] ?? ''}',
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ),
                            if (canCancel) Align(
                              alignment: Alignment.centerRight,
                              child: TextButton.icon(
                                onPressed: () => _cancel(leave),
                                icon: const Icon(Icons.cancel_outlined),
                                label: Text(AirwayText.tr('Cancel request', 'अनुरोध रद्द करें')),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
                ],
              ),
            ),
    );
  }
}
