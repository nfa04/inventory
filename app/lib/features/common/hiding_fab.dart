// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;

/// Tells its [builder] whether to show the floating button: hidden while the
/// list is scrolled down, so it never covers the buttons on the rows, and back
/// on scrolling up or when there is nothing left to scroll.
class HidingFab extends StatefulWidget {
  const HidingFab({super.key, required this.builder});
  final Widget Function(BuildContext context, bool showFab) builder;

  @override
  State<HidingFab> createState() => _HidingFabState();
}

class _HidingFabState extends State<HidingFab> {
  bool _show = true;

  void _set(bool v) {
    if (mounted && v != _show) setState(() => _show = v);
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollMetricsNotification>(
        onNotification: (n) {
          final m = n.metrics;
          if (m.axis == Axis.vertical && m.maxScrollExtent <= 0) _set(true);
          return false;
        },
        child: NotificationListener<UserScrollNotification>(
          onNotification: (n) {
            if (n.metrics.axis != Axis.vertical) return false;
            if (n.direction == ScrollDirection.forward) _set(true);
            if (n.direction == ScrollDirection.reverse &&
                n.metrics.maxScrollExtent > 0) {
              _set(false);
            }
            return false;
          },
          child: widget.builder(context, _show),
        ),
      );
}
