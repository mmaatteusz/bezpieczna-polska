import 'dart:math' as math;

import 'package:flutter/material.dart';

const _track = [
  Offset(-218, -69),
  Offset(-129, -116),
  Offset(-34, -104),
  Offset(46, -36),
  Offset(119, -42),
  Offset(205, 32),
  Offset(130, 99),
  Offset(46, 75),
  Offset(46, 75),
];

double? demoHeading(Offset from, Offset to) {
  final movement = to - from;
  return movement == Offset.zero ? null : math.atan2(movement.dx, -movement.dy);
}

void main() => runApp(
  MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData.dark(useMaterial3: true),
    home: const _DirectionDemo(),
  ),
);

class _DirectionDemo extends StatefulWidget {
  const _DirectionDemo();

  @override
  State<_DirectionDemo> createState() => _DirectionDemoState();
}

class _DirectionDemoState extends State<_DirectionDemo>
    with SingleTickerProviderStateMixin {
  late final AnimationController _playback = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 16),
  )..addStatusListener((_) => setState(() {}));

  double _rotation = 0;

  @override
  void dispose() {
    _playback.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('NEPTUN · Kierunek ikon')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text('Odtwarzanie fikcyjnego, zakończonego śladu.'),
          const SizedBox(height: 12),
          AnimatedBuilder(
            animation: _playback,
            builder: (context, _) {
              final position = _playback.value * (_track.length - 1);
              final index = math.min(position.floor(), _track.length - 2);
              final from = _track[index];
              final to = _track[index + 1];
              final heading = demoHeading(from, to);
              final point = Offset.lerp(from, to, position - index)!;
              final course = heading == null
                  ? 'Kurs nieokreślony'
                  : 'Kurs ${(heading * 180 / math.pi).round() % 360}°';
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Semantics(
                    image: true,
                    label: 'Ślad demonstracyjny. $course',
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: SizedBox(
                        height: 310,
                        child: CustomPaint(
                          painter: _DemoMap(point, heading, _rotation),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(course),
                  Slider(
                    value: _playback.value,
                    semanticFormatterCallback: (v) =>
                        'Pozycja na śladzie ${(v * 100).round()} procent',
                    onChanged: (value) {
                      _playback.stop();
                      _playback.value = value;
                      setState(() {});
                    },
                  ),
                ],
              );
            },
          ),
          Text('Obrót mapy ${_rotation.round()}°'),
          Slider(
            min: -180,
            max: 180,
            value: _rotation,
            semanticFormatterCallback: (v) => 'Obrót mapy ${v.round()} stopni',
            onChanged: (value) => setState(() => _rotation = value),
          ),
          Wrap(
            spacing: 10,
            children: [
              FilledButton(
                onPressed: () {
                  if (_playback.isAnimating) {
                    _playback.stop();
                    setState(() {});
                  } else {
                    _playback.forward(from: _playback.isCompleted ? 0 : null);
                  }
                },
                child: Text(_playback.isAnimating ? 'Wstrzymaj' : 'Odtwórz'),
              ),
              OutlinedButton(
                onPressed: () {
                  _playback.reset();
                  setState(() {});
                },
                child: const Text('Od początku'),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

class _DemoMap extends CustomPainter {
  const _DemoMap(this.point, this.heading, this.rotation);

  final Offset point;
  final double? heading;
  final double rotation;

  @override
  void paint(Canvas canvas, Size size) {
    final angle = rotation * math.pi / 180;
    final scale = size.shortestSide / 540;
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xff172831),
    );
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.rotate(angle);
    canvas.scale(scale);
    final grid = Paint()..color = const Color(0xff36525e);
    for (double line = -900; line <= 900; line += 46) {
      canvas.drawLine(Offset(line, -900), Offset(line, 900), grid);
      canvas.drawLine(Offset(-900, line), Offset(900, line), grid);
    }
    final track = Path()..addPolygon(_track, false);
    canvas.drawPath(
      track,
      Paint()
        ..color = const Color(0xff90b9c5)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2 / scale,
    );
    canvas.translate(point.dx, point.dy);
    canvas.scale(1 / scale);
    final marker = Paint()..color = const Color(0xffffd180);
    if (heading case final direction?) {
      canvas.rotate(direction);
      canvas.drawPath(
        Path()..addPolygon(const [
          Offset(0, -16),
          Offset(12, 11),
          Offset(0, 5),
          Offset(-12, 11),
        ], true),
        marker,
      );
    } else {
      canvas.drawCircle(Offset.zero, 8, marker);
    }
    canvas.restore();
    canvas.save();
    canvas.translate(size.width - 26, 28);
    canvas.rotate(angle);
    final compass = TextPainter(
      text: const TextSpan(
        text: '↑ N',
        style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    compass.paint(canvas, Offset(-compass.width / 2, -compass.height / 2));
    canvas.restore();
  }

  @override
  bool shouldRepaint(_DemoMap oldDelegate) =>
      oldDelegate.point != point ||
      oldDelegate.heading != heading ||
      oldDelegate.rotation != rotation;
}
