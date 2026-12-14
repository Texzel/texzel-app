import 'package:flutter/material.dart';
import 'package:omi/brand/brand.dart';

/// Which drawing of the TZ mark fits a size. At 32 logical pixels and up the colour mark is used
/// (whole T, coral corner cell, coral diagonal, bottom bar). Below 32 the plain one colour TZ is used,
/// with its own pixel grid: 16 for sizes up to 20, 22 for the rest (brand-kit `tokens.json`, `switch`).
enum MarkVariant { colour, small16, small22 }

const double kMarkColourMinSize = 32;

MarkVariant markVariantFor(double size) {
  if (size >= kMarkColourMinSize) return MarkVariant.colour;
  return size <= 20 ? MarkVariant.small16 : MarkVariant.small22;
}

/// The responsive TZ mark. [size] is the width and height. [onDark] picks paper for the T and the
/// bar (colour mark) or the one colour. Pass [color] to force the one colour variant at any size,
/// which is the rule for every single colour use.
class TexzelMark extends StatelessWidget {
  const TexzelMark({super.key, this.size = 32, this.onDark = true, this.color});

  final double size;
  final bool onDark;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final variant = color != null ? (size <= 20 ? MarkVariant.small16 : MarkVariant.small22) : markVariantFor(size);
    return Semantics(
      label: Brand.name,
      image: true,
      child: ExcludeSemantics(
        child: CustomPaint(
          size: Size.square(size),
          painter: MarkPainter(variant, color ?? (onDark ? BrandColors.paper : BrandColors.ink)),
        ),
      ),
    );
  }
}

class MarkPainter extends CustomPainter {
  MarkPainter(this.variant, this.ink);

  final MarkVariant variant;
  final Color ink;

  static const _small16 = [
    Rect.fromLTWH(2, 2, 12, 2),
    Rect.fromLTWH(2, 4, 2, 10),
    Rect.fromLTWH(5, 12, 9, 2),
    Rect.fromLTWH(11, 5, 3, 2),
    Rect.fromLTWH(8, 7, 3, 2),
    Rect.fromLTWH(5, 9, 3, 2),
  ];

  static const _small22 = [
    Rect.fromLTWH(3, 3, 16, 2),
    Rect.fromLTWH(3, 5, 2, 14),
    Rect.fromLTWH(7, 17, 12, 2),
    Rect.fromLTWH(16, 7, 3, 2),
    Rect.fromLTWH(13, 9, 3, 2),
    Rect.fromLTWH(10, 11, 3, 2),
    Rect.fromLTWH(7, 13, 3, 2),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..isAntiAlias = false;
    switch (variant) {
      case MarkVariant.small16:
        _grid(canvas, size, 16, _small16, paint..color = ink);
      case MarkVariant.small22:
        _grid(canvas, size, 22, _small22, paint..color = ink);
      case MarkVariant.colour:
        final s = size.width / 12;
        paint.isAntiAlias = true;
        canvas.save();
        canvas.scale(s);
        final t = Path()
          ..moveTo(0, 0)
          ..lineTo(12, 0)
          ..lineTo(12, 2)
          ..lineTo(2, 2)
          ..lineTo(2, 12)
          ..lineTo(0, 12)
          ..close();
        final diagonal = Path()
          ..moveTo(3, 9)
          ..lineTo(6, 9)
          ..lineTo(12, 3)
          ..lineTo(9, 3)
          ..close();
        canvas.drawPath(t, paint..color = ink);
        canvas.drawRect(const Rect.fromLTWH(3, 10, 9, 2), paint..color = ink);
        canvas.drawRect(const Rect.fromLTWH(0, 0, 2, 2), paint..color = BrandColors.accent);
        canvas.drawPath(diagonal, paint..color = BrandColors.accent);
        canvas.restore();
    }
  }

  void _grid(Canvas canvas, Size size, int units, List<Rect> rects, Paint paint) {
    final s = size.width / units;
    for (final r in rects) {
      canvas.drawRect(Rect.fromLTWH(r.left * s, r.top * s, r.width * s, r.height * s), paint);
    }
  }

  @override
  bool shouldRepaint(MarkPainter old) => old.variant != variant || old.ink != ink;
}

/// The mark and the name in a row, for an app bar title or a header. The mark is 24 high (the plain
/// TZ), so the name stays the main thing.
class TexzelTitle extends StatelessWidget {
  const TexzelTitle(this.title, {super.key, this.markSize = 24});
  final String title;
  final double markSize;

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        TexzelMark(size: markSize),
        const SizedBox(width: 8),
        Flexible(child: Text(title, overflow: TextOverflow.ellipsis)),
      ]);
}

/// An empty state: the mark at 32 in a plain slot, a line of text, and an optional action below.
class MarkEmpty extends StatelessWidget {
  const MarkEmpty(this.message, {super.key, this.action});
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 32, 16, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const TexzelMark(size: 32),
          const SizedBox(height: 12),
          Text(message, style: const TextStyle(color: Color(0xFF8A909B), fontSize: 13, height: 20 / 13)),
          if (action != null) Padding(padding: const EdgeInsets.only(top: 12), child: action),
        ]),
      );
}
