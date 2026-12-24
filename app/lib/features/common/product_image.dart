// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';

/// Product thumbnail. Without a picture (or offline) it shows the first letter
/// of [name] on a colour that is always the same for that name, so products
/// can still be told apart at a glance.
class ProductImage extends StatelessWidget {
  const ProductImage({
    super.key,
    required this.name,
    this.url,
    this.size = 56,
    this.radius = 12,
  });
  final String name;
  final String? url;
  final double size;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final placeholder = _Initial(name: name, size: size);
    final u = url;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: (u == null || u.isEmpty)
          ? placeholder
          : Image.network(
              u,
              width: size,
              height: size,
              fit: BoxFit.cover,
              webHtmlElementStrategy: WebHtmlElementStrategy.fallback,
              errorBuilder: (_, _, _) => placeholder,
              loadingBuilder: (c, child, p) => p == null ? child : placeholder,
            ),
    );
  }
}

class _Initial extends StatelessWidget {
  const _Initial({required this.name, required this.size});
  final String name;
  final double size;

  @override
  Widget build(BuildContext context) {
    final text = name.trim();
    // Not hashCode: that may differ between runs and platforms.
    final hash = text.toLowerCase().codeUnits.fold(
      7,
      (h, c) => (h * 31 + c) & 0xFFFFFF,
    );
    final hue = (hash % 12) * 30.0;
    final light = Theme.of(context).brightness == Brightness.light;
    final bg = HSLColor.fromAHSL(
      1,
      hue,
      light ? 0.45 : 0.25,
      light ? 0.89 : 0.25,
    );
    final fg = HSLColor.fromAHSL(
      1,
      hue,
      light ? 0.45 : 0.40,
      light ? 0.27 : 0.86,
    );
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        color: bg.toColor(),
        alignment: Alignment.center,
        child: text.isEmpty
            ? Icon(
                Icons.shopping_basket_outlined,
                color: fg.toColor(),
                size: size * 0.45,
              )
            : Text(
                text.characters.first.toUpperCase(),
                textScaler: TextScaler.noScaling,
                style: TextStyle(
                  color: fg.toColor(),
                  fontSize: size * 0.42,
                  height: 1,
                  fontWeight: FontWeight.w500,
                ),
              ),
      ),
    );
  }
}
