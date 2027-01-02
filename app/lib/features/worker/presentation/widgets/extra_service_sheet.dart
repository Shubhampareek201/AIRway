import 'package:flutter/material.dart';
import 'package:airway/features/worker/presentation/worker_money.dart';

typedef VisitExtras = ({
  String reason,
  List<Map<String, dynamic>> items,
  int minutes,
});

String? extraWorkHold(List<Map<String, dynamic>> items) {
  for (final item in items) {
    if (item['status'] == 'pending_customer') {
      return 'Waiting for customer approval';
    }
    if (item['status'] == 'approved' &&
        item['payment_choice'] == 'separate' &&
        item['payment_status'] == 'pending') {
      return 'Waiting for online payment';
    }
  }
  return null;
}

class _Line {
  String name = '', quantity = '1', price = '';

  int? get count => RegExp(r'^[0-9]{1,3}$').hasMatch(quantity)
      ? int.tryParse(quantity)
      : null;
  int? get pricePaise => price.length <= 10 ? workerPaise(price) : null;
  int get total {
    final n = count ?? 0;
    final cost = pricePaise ?? 0;
    return n < 1 || n > 100 || cost <= 0 ? 0 : n * cost;
  }
}

class ExtraServiceSheet extends StatefulWidget {
  const ExtraServiceSheet({super.key});

  @override
  State<ExtraServiceSheet> createState() => _ExtraServiceSheetState();
}

class _ExtraServiceSheetState extends State<ExtraServiceSheet> {
  final _form = GlobalKey<FormState>();
  final _lines = [_Line()];
  String _reason = '', _minutes = '';

  int get _subtotal => _lines.fold<int>(0, (sum, line) => sum + line.total);

  void _submit() {
    if (!_form.currentState!.validate() || _subtotal > 100000000) return;
    final VisitExtras result = (
      reason: _reason,
      items: [
        for (final line in _lines)
          <String, dynamic>{
            'description': line.name,
            'quantity': line.count!,
            'unit_price': line.price,
          },
      ],
      minutes: int.tryParse(_minutes) ?? 0,
    );
    Navigator.pop(context, result);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 18),
          child: Form(
            key: _form,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Add to this visit', style: theme.textTheme.titleLarge),
                const SizedBox(height: 6),
                const Text(
                  'Only include related work you can do on this visit. Wait for approval before starting.',
                ),
                TextFormField(
                  decoration: const InputDecoration(
                    labelText: 'Why is it needed?',
                  ),
                  maxLength: 500,
                  textInputAction: TextInputAction.next,
                  onChanged: (v) => _reason = v.trim(),
                  validator: (_) =>
                      _reason.isEmpty ? 'Explain the change' : null,
                ),
                for (final line in _lines)
                  Padding(
                    key: ObjectKey(line),
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: TextFormField(
                                decoration: const InputDecoration(
                                  labelText: 'Additional service',
                                  counterText: '',
                                ),
                                maxLength: 250,
                                textInputAction: TextInputAction.next,
                                onChanged: (v) => line.name = v.trim(),
                                validator: (_) => line.name.isEmpty
                                    ? 'Name the service'
                                    : null,
                              ),
                            ),
                            if (_lines.length > 1)
                              IconButton(
                                tooltip: 'Remove service',
                                onPressed: () =>
                                    setState(() => _lines.remove(line)),
                                icon: const Icon(Icons.remove_circle_outline),
                              ),
                          ],
                        ),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: TextFormField(
                                initialValue: line.quantity,
                                decoration: const InputDecoration(
                                  labelText: 'Quantity',
                                ),
                                keyboardType: TextInputType.number,
                                textInputAction: TextInputAction.next,
                                onChanged: (v) =>
                                    setState(() => line.quantity = v.trim()),
                                validator: (_) =>
                                    (line.count ?? 0) < 1 || line.count! > 100
                                    ? 'Use 1–100'
                                    : null,
                              ),
                            ),
                            const SizedBox(width: 16),
                            Expanded(
                              flex: 2,
                              child: TextFormField(
                                decoration: const InputDecoration(
                                  labelText: 'Unit price (₹)',
                                ),
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                      decimal: true,
                                    ),
                                onChanged: (v) =>
                                    setState(() => line.price = v.trim()),
                                validator: (_) => (line.pricePaise ?? 0) <= 0
                                    ? 'Use a price like 99.50'
                                    : null,
                              ),
                            ),
                          ],
                        ),
                        if (line.total > 0)
                          Align(
                            alignment: Alignment.centerRight,
                            child: Text(
                              workerMoney(line.total),
                              style: theme.textTheme.labelLarge,
                            ),
                          ),
                      ],
                    ),
                  ),
                if (_lines.length < 20)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () => setState(() => _lines.add(_Line())),
                      icon: const Icon(Icons.add),
                      label: const Text('Another service'),
                    ),
                  ),
                TextFormField(
                  key: const ValueKey('visit-minutes'),
                  decoration: const InputDecoration(
                    labelText: 'Extra minutes (optional)',
                  ),
                  keyboardType: TextInputType.number,
                  onChanged: (v) => _minutes = v.trim(),
                  validator: (_) =>
                      _minutes.isEmpty ||
                          (RegExp(r'^[0-9]{1,3}$').hasMatch(_minutes) &&
                              int.parse(_minutes) <= 600)
                      ? null
                      : 'Use 0–600 minutes',
                ),
                const SizedBox(height: 16),
                Text(
                  'Before tax  ·  ${workerMoney(_subtotal)}',
                  style: theme.textTheme.titleMedium,
                ),
                Text(
                  _subtotal > 100000000
                      ? 'Reduce the subtotal to ₹10,00,000 or less.'
                      : 'The customer will see any applicable tax before approval.',
                ),
                const SizedBox(height: 14),
                FilledButton(
                  onPressed: _submit,
                  child: const Text('Send for approval'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
