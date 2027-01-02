import 'package:airway/core/network/platform_io.dart';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/theme/airway_colors.dart';
import 'package:airway/core/widgets/customer_ui.dart';
import 'package:airway/features/payment/data/customer_money.dart';

Future<T?> _sheet<T>(BuildContext context, String title, IconData icon,
    Widget Function(BuildContext, StateSetter) content) => showModalBottomSheet<T>(
  context: context, isScrollControlled: true, useSafeArea: true, showDragHandle: true,
  backgroundColor: Colors.white, constraints: const BoxConstraints(maxWidth: 580),
  builder: (sheet) => SafeArea(top: false, child: SingleChildScrollView(
    keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
    padding: EdgeInsets.fromLTRB(18, 0, 18, MediaQuery.viewInsetsOf(sheet).bottom + 16),
    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        CustomerIcon(icon), const SizedBox(width: 10),
        Expanded(child: Text(title, style: CustomerUi.page)),
        IconButton(onPressed: () => Navigator.pop(sheet), icon: const Icon(Icons.close_rounded),
            tooltip: AirwayText.tr('Close', 'बंद करें')),
      ]),
      const SizedBox(height: 14),
      StatefulBuilder(builder: content),
    ]),
  )),
);

String _service(Map<String, dynamic> row) => row['service']?['service_title']?.toString() ??
    AirwayText.tr('Service', 'सेवा');

Future<bool?> reviewSchedule(BuildContext context, {
  required String service, required DateTime before, required DateTime after,
  required DateTime? drop, required bool shared,
}) {
  final t = AirwayText.tr;
  Widget time(String label, DateTime when, {bool highlight = false}) =>
      CustomerPanel(color: highlight ? CustomerUi.wash : CustomerUi.soft,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: CustomerUi.detail),
          const SizedBox(height: 4),
          Text(moneyDate(when.toIso8601String()), style: CustomerUi.heading),
          if (highlight && drop != null)
            Text('${t('Drop-off', 'ड्रॉप-ऑफ़')} · ${moneyDate(drop.toIso8601String())}',
                style: CustomerUi.detail),
        ]),
      );
  return _sheet<bool>(context, t('Confirm new time', 'नया समय पक्का करें'),
      Icons.edit_calendar_outlined, (sheet, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(service, style: CustomerUi.heading),
          const SizedBox(height: 6),
          Text(shared
              ? t('All eligible services in this shared appointment will move together.',
                  'इस साझा अपॉइंटमेंट की सभी योग्य सेवाओं का समय बदलेगा।')
              : t('Only this service will move.', 'केवल इस सेवा का समय बदलेगा।'), style: CustomerUi.detail),
          const SizedBox(height: 12),
          time(t('Current time', 'मौजूदा समय'), before),
          const SizedBox(height: 8),
          time(t('New time', 'नया समय'), after, highlight: true),
          const SizedBox(height: 14),
          FilledButton(style: CustomerUi.primary, onPressed: () => Navigator.pop(sheet, true),
              child: Text(t('Confirm reschedule', 'समय बदलें'))),
          TextButton(onPressed: () => Navigator.pop(sheet, false),
              child: Text(t('Keep current time', 'पुराना समय रखें'))),
        ],
      ));
}

Future<String?> reviewCancellation(BuildContext context, List<Map<String, dynamic>> rows,
    {required bool group}) {
  final t = AirwayText.tr;
  var reason = '';
  final affected = rows.where((r) => r['booking_status'] != 'cancelled').toList();
  final estimates = affected.map((r) => r['cancellation_policy']?['estimate']).whereType<Map>().toList();
  final preview = estimates.isNotEmpty && estimates.length == affected.length;
  int sum(String key) => estimates.fold<int>(0, (n, e) => n + paise(e[key]));
  Widget cost(String label, String key) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Wrap(alignment: WrapAlignment.spaceBetween, spacing: 12, children: [
      Text(label, style: CustomerUi.detail), Text('₹${decimalAmount(sum(key))}', style: CustomerUi.title),
    ]),
  );
  return _sheet<String>(context, group ? t('Cancel appointment?', 'अपॉइंटमेंट रद्द करें?')
      : t('Cancel service?', 'सेवा रद्द करें?'), Icons.event_busy_rounded, (sheet, _) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (group) Text(t('All services below will be cancelled. Other appointments will stay unchanged.',
          'नीचे की सभी सेवाएँ रद्द होंगी। बाकी अपॉइंटमेंट नहीं बदलेंगे।'), style: CustomerUi.detail),
      for (final row in affected)
        Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_service(row), style: CustomerUi.heading),
            Text(moneyDate(row['scheduled_at']), style: CustomerUi.detail),
            if (group && affected.length > 1 && row['cancellation_policy']?['estimate'] is Map)
              Text(t('Fee ${rupees(row['cancellation_policy']['estimate']['fee'])} · Estimated refund ${rupees(row['cancellation_policy']['estimate']['amount'])}',
                  'शुल्क ${rupees(row['cancellation_policy']['estimate']['fee'])} · अनुमानित रिफ़ंड ${rupees(row['cancellation_policy']['estimate']['amount'])}'),
                  style: CustomerUi.detail),
            if (row['cancellation_policy']?['same_service_day'] == true &&
                paise(row['cancellation_policy']?['estimate']?['fee']) > 0)
              Text(t('Cancelling today means no refund of this service’s advance. AIRway keeps the advance. You will not owe the balance.',
                  'आज रद्द करने पर इस सेवा का अग्रिम वापस नहीं मिलेगा। यह राशि AIRway के पास रहेगी। बाकी भुगतान नहीं देना होगा।'),
                  style: CustomerUi.detail.copyWith(color: CustomerUi.amber, fontWeight: FontWeight.w700))
            else if (row['cancellation_policy']?['late_fee_applies'] == true && row['cancellation_policy']?['same_service_day'] != true)
              Text(t('Late fee · ${row['cancellation_policy']['late_fee_percent']}% of the eligible advance',
                  'देरी शुल्क · लागू अग्रिम राशि का ${row['cancellation_policy']['late_fee_percent']}%'),
                  style: CustomerUi.detail.copyWith(color: CustomerUi.amber)),
          ],
        )),
      const SizedBox(height: 8),
      CustomerPanel(color: CustomerUi.soft, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (preview) ...[
          cost(t('Cancellation fee', 'रद्द करने का शुल्क'), 'fee'),
          if (sum('wallet_amount') > 0) cost(t('To AIRway wallet', 'AIRway वॉलेट में'), 'wallet_amount'),
          if (sum('gateway_amount') > 0) cost(t('To original method', 'मूल भुगतान माध्यम में'), 'gateway_amount'),
          const Divider(height: 14),
          cost(t('Estimated refund', 'अनुमानित रिफ़ंड'), 'amount'),
          if (affected.every((row) => row['cancellation_policy']?['fee_waived'] == true))
            Text(t('No cancellation fee while unassigned. Track the refund in Bill.',
                'प्रोफ़ेशनल तय होने तक रद्द करना मुफ़्त है। रिफ़ंड की स्थिति बिल में देखें।'), style: CustomerUi.detail)
          else
            Text(t('The final amount depends on payment and cancellation time.',
                'अंतिम राशि भुगतान और रद्द करने के समय पर निर्भर है।'), style: CustomerUi.detail),
        ] else
          Text(t('Refund estimate unavailable. Refresh the order to check before cancelling.',
              'रिफ़ंड का अनुमान उपलब्ध नहीं है। रद्द करने से पहले ऑर्डर रीफ़्रेश करके जाँचें।'), style: CustomerUi.detail),
      ])),
      if (!group) ...[
        const SizedBox(height: 16),
        TextField(maxLength: 300, maxLines: 2, onChanged: (v) => reason = v.trim(),
          decoration: InputDecoration(labelText: t('Reason (optional)', 'कारण (वैकल्पिक)'),
              border: const OutlineInputBorder())),
      ],
      const SizedBox(height: 12),
      FilledButton(onPressed: () => Navigator.pop(sheet, reason),
          style: CustomerUi.primary.copyWith(backgroundColor: const WidgetStatePropertyAll(AirwayColors.error)),
          child: Text(group ? t('Cancel appointment', 'अपॉइंटमेंट रद्द करें') : t('Cancel service', 'सेवा रद्द करें'))),
      TextButton(onPressed: () => Navigator.pop(sheet),
          child: Text(group ? t('Keep appointment', 'अपॉइंटमेंट रखें') : t('Keep service', 'सेवा रखें'))),
    ]);
  });
}

Future<({int rating, String comment})?> reviewProfessional(BuildContext context, Map<String, dynamic> row) {
  final t = AirwayText.tr;
  var rating = 0;
  var comment = '';
  final labels = [
    t('Select a rating', 'रेटिंग चुनें'), t('Poor', 'खराब'), t('Fair', 'साधारण'),
    t('Good', 'अच्छा'), t('Very good', 'बहुत अच्छा'), t('Excellent', 'शानदार'),
  ];
  return _sheet<({int rating, String comment})>(context, t('Rate your professional', 'प्रोफ़ेशनल को रेट करें'),
      Icons.star_outline_rounded, (sheet, update) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    Text(row['worker']?['name']?.toString() ?? _service(row), style: CustomerUi.heading),
    Text(_service(row), style: CustomerUi.detail),
    const SizedBox(height: 14),
    Wrap(alignment: WrapAlignment.center, children: [
      for (var i = 1; i <= 5; i++)
        Semantics(selected: rating == i, child: IconButton(
          tooltip: '$i / 5 · ${labels[i]}', onPressed: () => update(() => rating = i),
          icon: AnimatedScale(scale: rating == i ? 1.14 : 1, duration: CustomerUi.motion(context),
            child: Icon(i <= rating ? Icons.star_rounded : Icons.star_outline_rounded,
                size: 31, color: i <= rating ? const Color(0xFFE59A16) : CustomerUi.sub)),
        )),
    ]),
    AnimatedSwitcher(duration: CustomerUi.motion(context), child: Text(labels[rating],
        key: ValueKey(rating), style: CustomerUi.title)),
    const SizedBox(height: 20),
    TextField(maxLength: 500, maxLines: 3, onChanged: (v) => comment = v.trim(),
        decoration: InputDecoration(labelText: t('Comment (optional)', 'टिप्पणी (वैकल्पिक)'),
            border: const OutlineInputBorder())),
    const SizedBox(height: 12),
    FilledButton(style: CustomerUi.primary,
        onPressed: rating == 0 ? null : () => Navigator.pop(sheet, (rating: rating, comment: comment)),
        child: Text(t('Submit rating', 'रेटिंग भेजें'))),
  ]));
}

typedef IssueReport = ({String category, String outcome, String description, File? photo});

Future<IssueReport?> describeIssue(BuildContext context, Map<String, dynamic> row, bool noShow) {
  final t = AirwayText.tr;
  var category = noShow ? 'worker_conduct' : 'service_quality';
  var outcome = noShow ? 'investigation' : 'refund_review';
  var description = noShow ? 'The assigned professional did not arrive for the scheduled appointment.' : '';
  File? photo;
  var choosing = false;
  var failed = false;
  return _sheet<IssueReport>(context, t('Report a problem', 'समस्या बताएँ'), Icons.support_agent_rounded,
      (sheet, update) {
    Widget choice(String label, String value, Map<String, String> choices, ValueChanged<String> select) =>
        DropdownButtonFormField<String>(
          initialValue: value, isExpanded: true,
          decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
          items: [for (final option in choices.entries)
            DropdownMenuItem(value: option.key, child: Text(option.value, overflow: TextOverflow.ellipsis))],
          onChanged: (v) { if (v != null) update(() => select(v)); },
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(_service(row), style: CustomerUi.heading),
      const SizedBox(height: 16),
      choice(t('Issue type', 'समस्या'), category, {
        'service_quality': t('Service quality', 'सेवा की गुणवत्ता'),
        'damage': t('Property damage', 'नुकसान'),
        'payment': t('Payment or refund', 'भुगतान या रिफ़ंड'),
        'worker_conduct': t('Professional conduct', 'प्रोफ़ेशनल का व्यवहार'),
        'safety': t('Safety concern', 'सुरक्षा'), 'other': t('Other', 'अन्य'),
      }, (v) => category = v),
      const SizedBox(height: 14),
      choice(t('What would help?', 'आप क्या चाहते हैं?'), outcome, {
        'refund_review': t('Review my refund', 'रिफ़ंड जाँचें'),
        'rework': t('Request service recovery', 'सेवा दोबारा करवाएँ'),
        'investigation': t('Investigate this issue', 'समस्या की जाँच करें'),
        'other': t('Other', 'अन्य'),
      }, (v) => outcome = v),
      const SizedBox(height: 14),
      TextFormField(initialValue: description, maxLines: 4, maxLength: 5000,
          onChanged: (v) => update(() => description = v.trim()),
          decoration: InputDecoration(labelText: t('Describe what happened', 'समस्या का विवरण'),
              alignLabelWithHint: true, border: const OutlineInputBorder())),
      if (photo != null)
        Row(children: [
          ClipRRect(borderRadius: BorderRadius.circular(12), child: Image(image: pickedImage(photo!), width: 58, height: 58,
              fit: BoxFit.cover, errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined))),
          const SizedBox(width: 10),
          Expanded(child: Text(t('Photo attached', 'फ़ोटो जुड़ गई'), style: CustomerUi.title)),
          IconButton(tooltip: t('Remove photo', 'फ़ोटो हटाएँ'), icon: const Icon(Icons.close_rounded),
              onPressed: () => update(() => photo = null)),
        ])
      else
        OutlinedButton.icon(
          onPressed: choosing ? null : () async {
            update(() { choosing = true; failed = false; });
            try {
              final picked = await ImagePicker().pickImage(source: ImageSource.gallery, imageQuality: 85);
              if (sheet.mounted && picked != null) update(() => photo = pickedFile(picked));
            } catch (_) {
              if (sheet.mounted) update(() => failed = true);
            } finally {
              if (sheet.mounted) update(() => choosing = false);
            }
          },
          icon: const Icon(Icons.add_photo_alternate_outlined),
          label: Text(t('Attach a photo (optional)', 'फ़ोटो जोड़ें (वैकल्पिक)')),
        ),
      if (failed) Text(t('Photo unavailable. Try again.', 'फ़ोटो नहीं जुड़ी। फिर कोशिश करें।'), style: CustomerUi.detail),
      const SizedBox(height: 12),
      FilledButton(
        style: CustomerUi.primary,
        onPressed: choosing || description.isEmpty ? null : () => Navigator.pop(sheet,
            (category: category, outcome: outcome, description: description, photo: photo)),
        child: Text(t('Submit report', 'रिपोर्ट भेजें')),
      ),
    ]);
  });
}
