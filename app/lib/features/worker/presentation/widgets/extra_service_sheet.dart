import 'package:airway/core/localization/airway_text.dart';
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
                Text(AirwayText.tr('Add to this visit', 'इसी विज़िट में काम जोड़ें'), style: theme.textTheme.titleLarge),
                const SizedBox(height: 6),
                Text(
                  AirwayText.tr('Only include related work you can do on this visit. Wait for approval before starting.', 'केवल इसी विज़िट में किए जा सकने वाले संबंधित काम जोड़ें। शुरू करने से पहले मंज़ूरी का इंतज़ार करें।'),
                ),
                TextFormField(
                  decoration: InputDecoration(
                    labelText: AirwayText.tr('Why is it needed?', 'इसकी ज़रूरत क्यों है?'),
                  ),
                  maxLength: 500,
                  textInputAction: TextInputAction.next,
                  onChanged: (v) => _reason = v.trim(),
                  validator: (_) =>
                      _reason.isEmpty ? AirwayText.tr('Explain the change', 'बदलाव का कारण बताएँ') : null,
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
                                decoration: InputDecoration(
                                  labelText: AirwayText.tr('Additional service', 'अतिरिक्त सेवा'),
                                  counterText: '',
                                ),
                                maxLength: 250,
                                textInputAction: TextInputAction.next,
                                onChanged: (v) => line.name = v.trim(),
                                validator: (_) => line.name.isEmpty
                                    ? AirwayText.tr('Name the service', 'सेवा का नाम लिखें')
                                    : null,
                              ),
                            ),
                            if (_lines.length > 1)
                              IconButton(
                                tooltip: AirwayText.tr('Remove service', 'सेवा हटाएँ'),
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
                                decoration: InputDecoration(
                                  labelText: AirwayText.tr('Quantity', 'मात्रा'),
                                ),
                                keyboardType: TextInputType.number,
                                textInputAction: TextInputAction.next,
                                onChanged: (v) =>
                                    setState(() => line.quantity = v.trim()),
                                validator: (_) =>
                                    (line.count ?? 0) < 1 || line.count! > 100
                                    ? AirwayText.tr('Use 1–100', '1–100 के बीच मात्रा लिखें')
                                    : null,
                              ),
                            ),
                            const SizedBox(width: 16),
                            Expanded(
                              flex: 2,
                              child: TextFormField(
                                decoration: InputDecoration(
                                  labelText: AirwayText.tr('Unit price (₹)', 'प्रति इकाई कीमत (₹)'),
                                ),
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                      decimal: true,
                                    ),
                                onChanged: (v) =>
                                    setState(() => line.price = v.trim()),
                                validator: (_) => (line.pricePaise ?? 0) <= 0
                                    ? AirwayText.tr('Use a price like 99.50', '99.50 जैसी कीमत लिखें')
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
                      label: Text(AirwayText.tr('Another service', 'और सेवा जोड़ें')),
                    ),
                  ),
                TextFormField(
                  key: const ValueKey('visit-minutes'),
                  decoration: InputDecoration(
                    labelText: AirwayText.tr('Extra minutes (optional)', 'अतिरिक्त मिनट (वैकल्पिक)'),
                  ),
                  keyboardType: TextInputType.number,
                  onChanged: (v) => _minutes = v.trim(),
                  validator: (_) =>
                      _minutes.isEmpty ||
                          (RegExp(r'^[0-9]{1,3}$').hasMatch(_minutes) &&
                              int.parse(_minutes) <= 600)
                      ? null
                      : AirwayText.tr('Use 0–600 minutes', '0–600 मिनट लिखें'),
                ),
                const SizedBox(height: 16),
                Text(
                  AirwayText.tr('Before tax  ·  ${workerMoney(_subtotal)}', 'कर से पहले  ·  ${workerMoney(_subtotal)}'),
                  style: theme.textTheme.titleMedium,
                ),
                Text(
                  _subtotal > 100000000
                      ? AirwayText.tr('Reduce the subtotal to ₹10,00,000 or less.', 'उप-योग ₹10,00,000 या उससे कम करें।')
                      : AirwayText.tr('The customer will see any applicable tax before approval.', 'मंज़ूरी से पहले ग्राहक को लागू कर दिखेगा।'),
                ),
                const SizedBox(height: 14),
                FilledButton(
                  onPressed: _submit,
                  child: Text(AirwayText.tr('Send for approval', 'मंज़ूरी के लिए भेजें')),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
