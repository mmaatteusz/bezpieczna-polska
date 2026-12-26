import 'dart:math' show Point;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

const neptunMarkerTypes = [
  'uav',
  'fpv',
  'recon',
  'missile',
  'ballistic',
  'kab',
  'mig31k',
  'unknown',
];

String neptunMapIconId(String type) =>
    'neptun-icon-${neptunMarkerTypes.contains(type) ? type : 'unknown'}';

Color neptunMarkerAccent(String type) => switch (type) {
  'uav' => const Color(0xfff4ad53),
  'fpv' => const Color(0xffffd47e),
  'recon' => const Color(0xff74cde9),
  'missile' => const Color(0xffff837c),
  'ballistic' => const Color(0xffed8bb8),
  'kab' => const Color(0xffdc9a75),
  'mig31k' => const Color(0xffbea8ff),
  _ => const Color(0xffa7b9c8),
};

const neptunMarkerHitRadius = 18.0;

String neptunGroupType(List<String> types) =>
    types.every((type) => type == types.first) ? types.first : 'mixed';

/// Group intersecting touch targets without shrinking individual symbols.
List<List<int>> neptunMarkerGroups(List<Point> positions, double pixelRatio) {
  final groups = <List<int>>[];
  final spacing = 2 * neptunMarkerHitRadius * pixelRatio;
  for (var index = 0; index < positions.length; index++) {
    final position = positions[index];
    List<int>? nearest;
    var closest = spacing * spacing;
    for (final group in groups) {
      final anchor = positions[group.first];
      final dx = position.x - anchor.x;
      final dy = position.y - anchor.y;
      final distanceSquared = dx * dx + dy * dy;
      if (distanceSquared < closest) {
        nearest = group;
        closest = distanceSquared.toDouble();
      }
    }
    if (nearest == null) {
      groups.add([index]);
    } else {
      nearest.add(index);
    }
  }
  // A group is wider than a single glyph. Only merge if its actual
  // rectangle would collide. Recheck after a merge widens the anchor.
  double halfWidth(int n) => n == 1 ? 16 : neptunBadgeWidth(n) / 2;
  for (var i = 0; i < groups.length; i++) {
    final a = positions[groups[i].first];
    for (var j = i + 1; j < groups.length; j++) {
      final b = positions[groups[j].first];
      if ((a.y - b.y).abs() >= 34 * pixelRatio) continue;
      final gap = halfWidth(groups[i].length) + halfWidth(groups[j].length) + 3;
      if ((a.x - b.x).abs() >= gap * pixelRatio) continue;
      groups[i].addAll(groups.removeAt(j));
      i = -1;
      break;
    }
  }
  return groups;
}

double neptunBadgeWidth(int count) => 48.0 + 8 * (count.toString().length - 1);

Future<Uint8List> neptunIconPng(
  String type, {
  double pixelRatio = 1,
  int? count,
}) async {
  final width = ((count == null ? 40 : neptunBadgeWidth(count)) * pixelRatio)
      .ceil();
  final height = ((count == null ? 40 : 32) * pixelRatio).ceil();
  final recorder = ui.PictureRecorder();
  _MarkerPainter(
    type,
    count: count,
  ).paint(Canvas(recorder), Size(width.toDouble(), height.toDouble()));
  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(width, height);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      if (bytes == null) {
        throw StateError('Nie udało się utworzyć ikony NEPTUN');
      }
      return bytes.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}

class NeptunMarkerGlyph extends StatelessWidget {
  final String type;
  final double size;

  const NeptunMarkerGlyph({super.key, required this.type, this.size = 36});

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: Size.square(size), painter: _MarkerPainter(type));
}

class _MarkerPainter extends CustomPainter {
  final String type;
  final int? count;

  const _MarkerPainter(this.type, {this.count});

  @override
  void paint(Canvas canvas, Size size) {
    final value = count;
    final width = value == null ? 40.0 : neptunBadgeWidth(value);
    final height = value == null ? 40.0 : 32.0;
    canvas.save();
    canvas.scale(size.width / width, size.height / height);
    const ink = Color(0xff10202c);
    final accent = type == 'mixed'
        ? const Color(0xffcedce7)
        : neptunMarkerAccent(type);
    final history = type.startsWith('history-');
    if (!history) {
      final shape = value == null
          ? RRect.fromRectAndRadius(
              const Rect.fromLTWH(5, 5, 30, 30),
              const Radius.circular(15),
            )
          : RRect.fromRectAndRadius(
              Rect.fromLTWH(1, 1, width - 2, 30),
              const Radius.circular(11),
            );
      canvas.drawRRect(shape, Paint()..color = ink);
      canvas.drawRRect(
        shape,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3
          ..color = value == null ? const Color(0xff678394) : accent,
      );
    }
    canvas.save();
    canvas.translate(value == null ? 20 : 14, height / 2);
    canvas.scale(
      history
          ? 1.25
          : value == null
          ? 0.86
          : 0.76,
    );
    canvas.translate(-20, -20);
    if (history) _symbol(canvas, ink, ink, true);
    _symbol(canvas, const Color(0xfffbfcff), accent, false);
    canvas.restore();
    if (value != null) {
      final label = TextPainter(
        text: TextSpan(
          text: '$value',
          style: TextStyle(
            height: 1,
            fontSize: 14,
            fontWeight: FontWeight.w800,
            color: accent,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      canvas.save();
      canvas.translate((26 + width - 4) / 2, height / 2);
      final available = width - 30;
      if (label.width > available) canvas.scale(available / label.width);
      label.paint(canvas, Offset(-label.width / 2, -label.height / 2));
      canvas.restore();
      label.dispose();
    }
    canvas.restore();
  }

  void _symbol(Canvas canvas, Color color, Color accent, bool outline) {
    const center = Offset(20, 20);
    final glyph = Paint()
      ..color = color
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = 2.4
      ..style = outline ? PaintingStyle.stroke : PaintingStyle.fill;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = outline ? 4.1 : 1.85
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    final detail = Paint()..color = accent;
    if (type == 'history-direction') {
      canvas.drawPath(
        Path()
          ..moveTo(20, 10)
          ..lineTo(28, 29)
          ..lineTo(20, 25)
          ..lineTo(12, 29)
          ..close(),
        glyph,
      );
      return;
    }
    if (type == 'history-point') {
      canvas.drawCircle(center, 5, glyph);
      return;
    }

    // Upright pictograms describe categories at a glance on both basemaps.
    switch (type) {
      case 'mixed':
        for (final offset in const [Offset(0, -5), Offset.zero, Offset(0, 5)]) {
          canvas.drawPath(
            Path()
              ..moveTo(10, 20 + offset.dy)
              ..lineTo(20, 25 + offset.dy)
              ..lineTo(30, 20 + offset.dy),
            stroke,
          );
        }
      case 'uav':
        canvas.drawPath(
          Path()
            ..moveTo(20, 10)
            ..quadraticBezierTo(22.1, 10, 22.8, 15)
            ..lineTo(30.7, 18.1)
            ..lineTo(30.7, 21.6)
            ..lineTo(22.4, 20.6)
            ..lineTo(22.3, 25.8)
            ..lineTo(26, 27.2)
            ..lineTo(26, 29.7)
            ..lineTo(20, 28.7)
            ..lineTo(14, 29.7)
            ..lineTo(14, 27.2)
            ..lineTo(17.7, 25.8)
            ..lineTo(17.6, 20.6)
            ..lineTo(9.3, 21.6)
            ..lineTo(9.3, 18.1)
            ..lineTo(17.2, 15)
            ..quadraticBezierTo(17.9, 10, 20, 10)
            ..close(),
          glyph,
        );
      case 'fpv':
        for (final rotor in const [
          Offset(12.6, 12.6),
          Offset(27.4, 12.6),
          Offset(12.6, 27.4),
          Offset(27.4, 27.4),
        ]) {
          canvas.drawLine(center, Offset.lerp(center, rotor, 0.71)!, stroke);
          canvas.drawCircle(rotor, 2.9, stroke);
          canvas.drawCircle(rotor, 0.85, detail);
        }
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(center: center, width: 8, height: 8),
            const Radius.circular(2.3),
          ),
          glyph,
        );
      case 'recon':
        canvas.drawPath(
          Path()
            ..moveTo(10, 20)
            ..quadraticBezierTo(20, 7.5, 30, 20)
            ..quadraticBezierTo(20, 32.5, 10, 20)
            ..close(),
          stroke,
        );
        canvas.drawCircle(center, 3.4, glyph);
        canvas.drawCircle(center, 1.65, detail);
      case 'missile':
        canvas.drawPath(
          Path()
            ..moveTo(20, 8.8)
            ..quadraticBezierTo(23.2, 11, 23, 15.4)
            ..lineTo(23, 17.5)
            ..lineTo(29.1, 22.4)
            ..lineTo(23, 23)
            ..lineTo(23, 26.8)
            ..lineTo(25.3, 29.7)
            ..lineTo(14.7, 29.7)
            ..lineTo(17, 26.8)
            ..lineTo(17, 23)
            ..lineTo(10.9, 22.4)
            ..lineTo(17, 17.5)
            ..lineTo(17, 15.4)
            ..quadraticBezierTo(16.8, 11, 20, 8.8)
            ..close(),
          glyph,
        );
        canvas.drawRect(const Rect.fromLTWH(17, 23.9, 6, 1.5), detail);
      case 'ballistic':
        canvas.drawPath(
          Path()
            ..moveTo(20, 8.7)
            ..quadraticBezierTo(23.8, 11.7, 23.4, 17)
            ..lineTo(23.2, 25.6)
            ..lineTo(25.5, 30)
            ..lineTo(20, 28.4)
            ..lineTo(14.5, 30)
            ..lineTo(16.8, 25.6)
            ..lineTo(16.6, 17)
            ..quadraticBezierTo(16.2, 11.7, 20, 8.7)
            ..close(),
          glyph,
        );
        canvas.drawRect(const Rect.fromLTWH(16.9, 20.6, 6.2, 2), detail);
      case 'kab':
        canvas.drawPath(
          Path()
            ..moveTo(14, 11)
            ..lineTo(17.7, 12.6)
            ..lineTo(22.3, 12.6)
            ..lineTo(26, 11)
            ..lineTo(24.2, 18)
            ..quadraticBezierTo(26, 25.8, 20, 30)
            ..quadraticBezierTo(14, 25.8, 15.8, 18)
            ..close(),
          glyph,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            const Rect.fromLTWH(16, 18, 8, 2.4),
            const Radius.circular(1.2),
          ),
          detail,
        );
      case 'mig31k':
        canvas.drawPath(
          Path()
            ..moveTo(20, 8.7)
            ..quadraticBezierTo(22.1, 10.2, 22.4, 15.2)
            ..lineTo(29.9, 23.2)
            ..lineTo(23.1, 22.2)
            ..lineTo(22.8, 26.5)
            ..lineTo(26, 30.6)
            ..lineTo(20, 28.5)
            ..lineTo(14, 30.6)
            ..lineTo(17.2, 26.5)
            ..lineTo(16.9, 22.2)
            ..lineTo(10.1, 23.2)
            ..lineTo(17.6, 15.2)
            ..quadraticBezierTo(17.9, 10.2, 20, 8.7)
            ..close(),
          glyph,
        );
        canvas.drawCircle(const Offset(20, 15), 1.2, detail);
      default:
        canvas.drawPath(
          Path()
            ..moveTo(20, 10.4)
            ..lineTo(29.6, 20)
            ..lineTo(20, 29.6)
            ..lineTo(10.4, 20)
            ..close(),
          stroke,
        );
        canvas.drawLine(const Offset(20, 15.4), const Offset(20, 20.7), stroke);
        canvas.drawCircle(const Offset(20, 24), 1.1, glyph);
    }
  }

  @override
  bool shouldRepaint(_MarkerPainter oldDelegate) =>
      oldDelegate.type != type || oldDelegate.count != count;
}
