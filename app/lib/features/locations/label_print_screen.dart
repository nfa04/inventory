// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/providers.dart';
import '../../data/db/database.dart';
import '../common/errors.dart';
import 'label_pdf.dart';
import 'label_service.dart';

/// Pick locations, preview the sticker sheet, print or save the PDF.
class LabelPrintScreen extends ConsumerStatefulWidget {
  const LabelPrintScreen({super.key});
  @override
  ConsumerState<LabelPrintScreen> createState() => _LabelPrintState();
}

class _LabelPrintState extends ConsumerState<LabelPrintScreen> {
  final _selected = <String>{};
  bool _busy = false;
  late final Future<List<({Location location, String path})>> _all = ref
      .read(locationRepoProvider)
      .listWithPaths();

  Future<List<LabelData>> _labels(
    List<({Location location, String path})> all,
  ) async {
    final repo = ref.read(locationRepoProvider);
    final out = <LabelData>[];
    for (final e in all.where((e) => _selected.contains(e.location.id))) {
      final code = await ensureLocationCode(repo, e.location);
      out.add(LabelData(name: e.location.name, path: e.path, code: code));
    }
    return out;
  }

  Future<void> _go(
    List<({Location location, String path})> all, {
    required bool share,
  }) async {
    setState(() => _busy = true);
    try {
      final labels = await _labels(all);
      final bytes = await buildLabelsPdf(labels);
      if (share) {
        await Printing.sharePdf(bytes: bytes, filename: 'location-labels.pdf');
      } else {
        await Printing.layoutPdf(
          name: 'location-labels.pdf',
          onLayout: (_) async => bytes,
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(friendlyError(e))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: _all,
      builder: (context, snap) {
        final all = snap.data ?? const [];
        final selectedItems = all
            .where((e) => _selected.contains(e.location.id))
            .toList();
        return Scaffold(
          appBar: AppBar(
            title: const Text('Print labels'),
            actions: [
              TextButton(
                onPressed: all.isEmpty
                    ? null
                    : () => setState(() {
                        if (_selected.length == all.length) {
                          _selected.clear();
                        } else {
                          _selected.addAll(all.map((e) => e.location.id));
                        }
                      }),
                child: Text(
                  _selected.length == all.length && all.isNotEmpty
                      ? 'Select none'
                      : 'Select all',
                ),
              ),
            ],
          ),
          bottomNavigationBar: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _selected.isEmpty || _busy
                          ? null
                          : () => _go(all, share: true),
                      icon: const Icon(Icons.picture_as_pdf),
                      label: const Text('Save PDF'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      key: const Key('printLabels'),
                      onPressed: _selected.isEmpty || _busy
                          ? null
                          : () => _go(all, share: false),
                      icon: const Icon(Icons.print),
                      label: Text('Print (${_selected.length})'),
                    ),
                  ),
                ],
              ),
            ),
          ),
          body: !snap.hasData
              ? const Center(child: CircularProgressIndicator())
              : all.isEmpty
              ? const Center(child: Text('Create some locations first.'))
              : LayoutBuilder(
                  builder: (context, c) {
                    final list = ListView(
                      children: [
                        const Padding(
                          padding: EdgeInsets.fromLTRB(16, 8, 16, 8),
                          child: Text(
                            'A4 sticker sheet, 3 × 7 labels. Locations '
                            'without a code get a new one automatically.',
                          ),
                        ),
                        for (final e in all)
                          CheckboxListTile(
                            value: _selected.contains(e.location.id),
                            onChanged: (v) => setState(
                              () => v == true
                                  ? _selected.add(e.location.id)
                                  : _selected.remove(e.location.id),
                            ),
                            title: Text(e.path),
                            subtitle: Text(
                              e.location.code ?? 'No code yet',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                            secondary: e.location.code == null
                                ? const Icon(Icons.qr_code_2_outlined)
                                : const Icon(Icons.qr_code_2),
                          ),
                      ],
                    );
                    if (c.maxWidth < 900) return list;
                    return Row(
                      children: [
                        Expanded(child: list),
                        const VerticalDivider(width: 1),
                        Expanded(child: _Preview(items: selectedItems)),
                      ],
                    );
                  },
                ),
        );
      },
    );
  }
}

class _Preview extends StatelessWidget {
  const _Preview({required this.items});
  final List<({Location location, String path})> items;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      return const Center(child: Text('Select locations to preview labels'));
    }
    return GridView.extent(
      maxCrossAxisExtent: 240,
      padding: const EdgeInsets.all(16),
      mainAxisSpacing: 8,
      crossAxisSpacing: 8,
      childAspectRatio: 63.5 / 38.1,
      children: [
        for (final e in items)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  QrImageView(
                    data: e.location.code ?? 'INVLOC:??????',
                    size: 64,
                    backgroundColor: Colors.white,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      e.location.name,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelLarge,
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
