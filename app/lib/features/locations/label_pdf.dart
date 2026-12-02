// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

class LabelData {
  const LabelData({required this.name, required this.path, required this.code});
  final String name;

  /// "Kitchen › Pantry › Shelf 2"
  final String path;

  /// The QR payload, e.g. `INVLOC:7K3QX9`.
  final String code;
}

/// DejaVu Sans regular + bold, loaded once from the asset bundle. The PDF
/// built-in fonts only cover Latin-1, so umlauts beyond it, "›" or non-Latin
/// names would not render.
pw.ThemeData? _theme;
Future<pw.ThemeData> _labelTheme() async {
  if (_theme != null) return _theme!;
  Future<pw.Font> load(String name) async =>
      pw.Font.ttf(await rootBundle.load('assets/fonts/$name'));
  return _theme = pw.ThemeData.withFont(
    base: await load('DejaVuSans.ttf'),
    bold: await load('DejaVuSans-Bold.ttf'),
  );
}

const labelColumns = 3;
const labelRows = 7;

/// A4 sticker sheet (3 x 7, 63.5 x 38.1 mm cells): QR code on the left, the
/// location name, its path and the code on the right.
Future<Uint8List> buildLabelsPdf(List<LabelData> labels) async {
  final theme = await _labelTheme();
  final doc = pw.Document(
    theme: theme,
    title: 'Location labels',
    author: 'Home Inventory',
    creator: 'Home Inventory',
  );
  const perPage = labelColumns * labelRows;
  final cellW = 63.5 * PdfPageFormat.mm;
  final cellH = 38.1 * PdfPageFormat.mm;

  for (var start = 0; start < labels.length; start += perPage) {
    final page = labels.skip(start).take(perPage).toList();
    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: pw.EdgeInsets.symmetric(
          horizontal: (PdfPageFormat.a4.width - labelColumns * cellW) / 2,
          vertical: (PdfPageFormat.a4.height - labelRows * cellH) / 2,
        ),
        build: (ctx) => pw.Wrap(
          children: [
            for (final l in page)
              pw.SizedBox(width: cellW, height: cellH, child: _cell(l)),
          ],
        ),
      ),
    );
  }
  if (labels.isEmpty) {
    doc.addPage(pw.Page(build: (_) => pw.Center(child: pw.Text('No labels'))));
  }
  return doc.save();
}

pw.Widget _cell(LabelData l) {
  return pw.Container(
    padding: const pw.EdgeInsets.all(6),
    child: pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.center,
      children: [
        pw.BarcodeWidget(
          barcode: pw.Barcode.qrCode(),
          data: l.code,
          width: 26 * PdfPageFormat.mm,
          height: 26 * PdfPageFormat.mm,
          drawText: false,
        ),
        pw.SizedBox(width: 6),
        pw.Expanded(
          child: pw.Column(
            mainAxisAlignment: pw.MainAxisAlignment.center,
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text(
                l.name,
                maxLines: 2,
                style: pw.TextStyle(
                  fontSize: 12,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
              if (l.path != l.name)
                pw.Text(
                  l.path,
                  maxLines: 3,
                  style: const pw.TextStyle(fontSize: 7),
                ),
              pw.SizedBox(height: 3),
              pw.Text(l.code, style: const pw.TextStyle(fontSize: 6)),
            ],
          ),
        ),
      ],
    ),
  );
}
