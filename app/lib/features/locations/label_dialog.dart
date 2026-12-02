// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:printing/printing.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'label_pdf.dart';

/// Shows a location's label (QR + name) with a print button.
Future<void> showLabelDialog(BuildContext context, LabelData label) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(label.name),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            color: Colors.white,
            padding: const EdgeInsets.all(12),
            child: QrImageView(
              data: label.code,
              size: 200,
              backgroundColor: Colors.white,
            ),
          ),
          const SizedBox(height: 8),
          SelectableText(label.code),
          Text(label.path, style: Theme.of(ctx).textTheme.bodySmall),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Close'),
        ),
        FilledButton.icon(
          icon: const Icon(Icons.print),
          label: const Text('Print'),
          onPressed: () async {
            final bytes = await buildLabelsPdf([label]);
            await Printing.layoutPdf(
              name: 'label-${label.code}.pdf',
              onLayout: (_) async => bytes,
            );
          },
        ),
      ],
    ),
  );
}
