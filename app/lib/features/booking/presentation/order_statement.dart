import 'dart:convert';
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

String orderStatement(Map<String, dynamic> order) {
  final currency = order['currency'];
  final lines = [
    'AIRway order statement #${order['id']}',
    'Order status: ${order['status']}',
    '',
    for (final item in order['items'] as List) ...[
      '${item['service']?['service_title'] ?? 'Service'} × ${item['quantity']} — $currency ${item['line_total']} (${item['booking_status']})',
      for (final refund in item['refunds'] ?? [])
        'Refund #${refund['id']}: $currency ${refund['amount']} (${refund['status']})',
    ],
    '',
    'Subtotal: $currency ${order['subtotal']}',
    'Discount: $currency ${order['discount_amount']}',
    'Tax: $currency ${order['tax_amount']}',
    'Order total: $currency ${order['total_amount']}',
  ];
  return lines.join('\n');
}

Future<void> showOrderStatement(BuildContext context, Map<String, dynamic> order) async {
  final statement = orderStatement(order);
  await showDialog<void>(context: context, builder: (dialog) => AlertDialog(
    title: const Text('Order statement'),
    content: SingleChildScrollView(child: SelectableText(statement)),
    actions: [
      TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Close')),
      TextButton.icon(icon: const Icon(Icons.share), label: const Text('Save or share'),
        onPressed: () async {
          final name = 'AIRway-order-${order['id']}.txt';
          final box = dialog.findRenderObject() as RenderBox?;
          try {
            await SharePlus.instance.share(ShareParams(
              files: [XFile.fromData(Uint8List.fromList(utf8.encode(statement)), mimeType: 'text/plain', name: name)],
              fileNameOverrides: [name],
              sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size,
            ));
          } catch (_) {
            if (dialog.mounted) ScaffoldMessenger.of(dialog).showSnackBar(
              const SnackBar(content: Text('Could not share the order statement. Please try again.')));
          }
        }),
    ],
  ));
}
